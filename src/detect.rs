use anyhow::{Context, Result, bail};
use ort::environment::Environment;
use ort::session::Session;
use ort::value::TensorRef;

use crate::config::DetectionConfig;
use crate::types::{BBox, Detection, Frame, VehicleClass};

const VEHICLE_COCO_IDS: [usize; 4] = [2, 3, 5, 7];
const STRIDES: [u32; 3] = [8, 16, 32];

pub struct Detector {
    session: Session,
    cfg: DetectionConfig,
}

impl Detector {
    pub fn load(env: &Environment, cfg: &DetectionConfig) -> Result<Self> {
        if !std::path::Path::new(&cfg.model).exists() {
            bail!(
                "model file not found: {} (download yolox_tiny.onnx, see README)",
                cfg.model
            );
        }
        let session = Session::builder(env)
            .map_err(|e| anyhow::anyhow!("creating ONNX session builder: {e}"))?
            .with_intra_threads(cfg.ort_intra_threads)
            .map_err(|e| anyhow::anyhow!("setting intra threads: {e}"))?
            .with_inter_threads(cfg.ort_inter_threads)
            .map_err(|e| anyhow::anyhow!("setting inter threads: {e}"))?
            .commit_from_file(&cfg.model)
            .with_context(|| format!("loading model {}", cfg.model))?;
        Ok(Self {
            session,
            cfg: cfg.clone(),
        })
    }

    /// Detect vehicles below `score_threshold` are dropped. Pass the tracking
    /// low threshold here when tracking is on so ByteTrack stage 2 gets them.
    pub fn detect(&mut self, frame: &Frame, score_threshold: f32) -> Result<Vec<Detection>> {
        let input = preprocess(frame, self.cfg.input_size);
        let tensor = TensorRef::from_array_view((
            vec![
                1usize,
                3,
                self.cfg.input_size as usize,
                self.cfg.input_size as usize,
            ],
            input.as_slice(),
        ))
        .context("building input tensor")?;
        let outputs = self
            .session
            .run(ort::inputs![tensor])
            .context("running YOLOX inference")?;
        let (shape, vals) = outputs[0]
            .try_extract_tensor::<f32>()
            .context("reading YOLOX output")?;
        let dims: Vec<i64> = shape.iter().copied().collect();
        decode_yolox(
            vals,
            &dims,
            self.cfg.input_size,
            frame.width,
            frame.height,
            score_threshold,
            self.cfg.nms_iou_threshold,
        )
    }
}

/// YOLOX preprocessing: resize keeping aspect ratio to fit `size`×`size`,
/// anchor at the top-left, pad the remainder with gray 114, keep BGR order
/// and raw 0–255 values, planar CHW.
pub fn preprocess(frame: &Frame, size: u32) -> Vec<f32> {
    let s = size as usize;
    let mut out = vec![114.0f32; 3 * s * s];
    let (w, h) = (frame.width as f32, frame.height as f32);
    if w == 0.0 || h == 0.0 {
        return out;
    }
    let scale = (size as f32 / w).min(size as f32 / h);
    let rw = ((w * scale) as usize).min(s).max(1);
    let rh = ((h * scale) as usize).min(s).max(1);
    for y in 0..rh {
        let src_y = ((y as f32 / scale) as usize).min(frame.height as usize - 1);
        for x in 0..rw {
            let src_x = ((x as f32 / scale) as usize).min(frame.width as usize - 1);
            let si = (src_y * frame.width as usize + src_x) * 3;
            if si + 2 >= frame.data.len() {
                continue;
            }
            for c in 0..3 {
                out[c * s * s + y * s + x] = frame.data[si + c] as f32;
            }
        }
    }
    out
}

/// Decode a YOLOX output buffer. Accepts `[1, N, 85]` (official export) and
/// defensively `[1, 85, N]`. Grid anchors are generated for strides 8/16/32
/// in row-major order per level, matching the official demo.
pub fn decode_yolox(
    vals: &[f32],
    dims: &[i64],
    input_size: u32,
    frame_w: u32,
    frame_h: u32,
    score_threshold: f32,
    nms_iou: f32,
) -> Result<Vec<Detection>> {
    if dims.len() != 3 || dims[0] != 1 {
        bail!("unexpected YOLOX output shape {dims:?}, expected [1, N, 85]");
    }
    let (rows, cols, transposed) = if dims[2] == 85 {
        (dims[1] as usize, 85usize, false)
    } else if dims[1] == 85 {
        (dims[2] as usize, 85usize, true)
    } else {
        bail!("unexpected YOLOX output shape {dims:?}, expected last/first dim 85");
    };
    let at = |row: usize, col: usize| -> f32 {
        if transposed {
            vals[row + col * rows]
        } else {
            vals[row * cols + col]
        }
    };

    // Anchor (grid_x, grid_y, stride) per row, in official order.
    let mut anchors: Vec<(u32, u32, u32)> = Vec::with_capacity(rows);
    for stride in STRIDES {
        let grid = input_size / stride;
        for gy in 0..grid {
            for gx in 0..grid {
                anchors.push((gx, gy, stride));
            }
        }
    }
    if anchors.len() != rows {
        bail!(
            "YOLOX output has {rows} rows but input_size {input_size} implies {} anchors",
            anchors.len()
        );
    }

    let scale =
        (input_size as f32 / frame_w.max(1) as f32).min(input_size as f32 / frame_h.max(1) as f32);
    let mut dets = Vec::new();
    for (row, &(gx, gy, stride)) in anchors.iter().enumerate() {
        let objectness = at(row, 4);
        if !objectness.is_finite() || objectness <= 0.0 {
            continue;
        }
        // Best vehicle class only (score = objectness × class score).
        let mut best: Option<(VehicleClass, f32)> = None;
        for &coco in &VEHICLE_COCO_IDS {
            let score = objectness * at(row, 5 + coco);
            if best.is_none_or(|(_, bs)| score > bs) {
                best = Some((VehicleClass::from_coco(coco).unwrap(), score));
            }
        }
        let Some((class, confidence)) = best else {
            continue;
        };
        if confidence < score_threshold || !confidence.is_finite() {
            continue;
        }
        let cx = (at(row, 0) + gx as f32) * stride as f32;
        let cy = (at(row, 1) + gy as f32) * stride as f32;
        let bw = at(row, 2).exp() * stride as f32;
        let bh = at(row, 3).exp() * stride as f32;
        if !cx.is_finite() || !cy.is_finite() || !bw.is_finite() || !bh.is_finite() {
            continue;
        }
        let bbox = BBox::new(
            (cx - bw / 2.0) / scale,
            (cy - bh / 2.0) / scale,
            bw / scale,
            bh / scale,
        )
        .clamped(frame_w, frame_h);
        if bbox.width > 0.0 && bbox.height > 0.0 {
            dets.push(Detection {
                class,
                confidence,
                bbox,
            });
        }
    }
    Ok(nms(dets, nms_iou))
}

/// Greedy NMS across all vehicle classes combined, so one vehicle is never
/// reported as both car and truck.
pub fn nms(mut dets: Vec<Detection>, iou_threshold: f32) -> Vec<Detection> {
    dets.sort_by(|a, b| b.confidence.total_cmp(&a.confidence));
    let mut kept: Vec<Detection> = Vec::with_capacity(dets.len());
    for det in dets {
        if kept.iter().all(|k| k.bbox.iou(&det.bbox) <= iou_threshold) {
            kept.push(det);
        }
    }
    kept
}

#[cfg(test)]
mod tests {
    use super::*;

    fn blank_output(rows: usize) -> Vec<f32> {
        vec![0.0; rows * 85]
    }

    #[test]
    fn decodes_known_anchor() {
        // input 416, frame 832x416 -> scale 0.5. Stride-8 grid (10,5):
        // center = ((0+10)*8, (0+5)*8) = (80,40); size = exp(0)*8 = 8.
        // In frame coords: center (160,80), size 16 -> box (152,72,16,16).
        let rows = 3549;
        let mut vals = blank_output(rows);
        let row = 5 * 52 + 10; // first stride level, grid 52
        let base = row * 85;
        vals[base + 4] = 1.0; // objectness
        vals[base + 5 + 2] = 0.9; // car
        let dets = decode_yolox(&vals, &[1, rows as i64, 85], 416, 832, 416, 0.4, 0.45).unwrap();
        assert_eq!(dets.len(), 1);
        assert_eq!(dets[0].class, VehicleClass::Car);
        assert!((dets[0].confidence - 0.9).abs() < 1e-6);
        assert!(
            (dets[0].bbox.x - 152.0).abs() < 1e-3,
            "got {:?}",
            dets[0].bbox
        );
        assert!((dets[0].bbox.y - 72.0).abs() < 1e-3);
        assert!((dets[0].bbox.width - 16.0).abs() < 1e-3);
    }

    #[test]
    fn ignores_non_vehicles_and_low_scores() {
        let rows = 3549;
        let mut vals = blank_output(rows);
        // Row 0: person (0) confident, car weak -> below threshold after objectness.
        vals[4] = 1.0;
        vals[5] = 0.99;
        vals[5 + 2] = 0.2;
        let dets = decode_yolox(&vals, &[1, rows as i64, 85], 416, 640, 480, 0.4, 0.45).unwrap();
        assert!(dets.is_empty());
    }

    #[test]
    fn nms_suppresses_duplicates_across_classes() {
        let d = |class, conf, x| Detection {
            class,
            confidence: conf,
            bbox: BBox::new(x, 0.0, 100.0, 50.0),
        };
        let out = nms(
            vec![
                d(VehicleClass::Car, 0.9, 0.0),
                d(VehicleClass::Truck, 0.8, 5.0),
                d(VehicleClass::Bus, 0.7, 500.0),
            ],
            0.45,
        );
        assert_eq!(out.len(), 2);
        assert_eq!(out[0].class, VehicleClass::Car);
    }
}
