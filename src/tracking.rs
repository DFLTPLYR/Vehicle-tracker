//! Minimal ByteTrack: constant-velocity prediction, two-stage IoU matching
//! (high-score detections first, then low-score), new tracks only from high
//! detections, expiry by wall-clock time rather than frame count.

use crate::config::TrackingConfig;
use crate::types::{BBox, Detection, TrackedDetection, VehicleClass};

#[derive(Debug, Clone)]
struct Track {
    id: u64,
    bbox: BBox,
    vel_x: f32, // px per second, center velocity
    vel_y: f32,
    votes: [u32; 4],
    last_seen_ms: i64,
}

impl Track {
    fn class(&self) -> VehicleClass {
        let classes = VehicleClass::all();
        let (idx, _) = self
            .votes
            .iter()
            .enumerate()
            .max_by_key(|pair| *pair.1)
            .unwrap_or((0, &0));
        classes[idx]
    }
    fn predicted(&self, now_ms: i64) -> BBox {
        let dt = ((now_ms - self.last_seen_ms).max(0) as f32) / 1000.0;
        BBox::new(
            self.bbox.x + self.vel_x * dt,
            self.bbox.y + self.vel_y * dt,
            self.bbox.width,
            self.bbox.height,
        )
    }
}

pub struct Tracker {
    tracks: Vec<Track>,
    next_id: u64,
    cfg: TrackingConfig,
}

impl Tracker {
    pub fn new(cfg: &TrackingConfig) -> Self {
        Self {
            tracks: Vec::new(),
            next_id: 1,
            cfg: cfg.clone(),
        }
    }

    pub fn reset(&mut self) {
        self.tracks.clear();
        self.next_id = 1;
    }

    fn class_index(class: VehicleClass) -> usize {
        VehicleClass::all()
            .iter()
            .position(|&c| c == class)
            .unwrap_or(0)
    }

    /// Greedy IoU matching; returns (track_idx, det_idx) pairs above threshold.
    fn match_stage(
        tracks: &[Track],
        dets: &[&Detection],
        predicted: &[BBox],
        iou_threshold: f32,
    ) -> Vec<(usize, usize)> {
        let mut candidates: Vec<(f32, usize, usize)> = Vec::new();
        for (ti, _) in tracks.iter().enumerate() {
            for (di, det) in dets.iter().enumerate() {
                let iou = predicted[ti].iou(&det.bbox);
                if iou >= iou_threshold {
                    candidates.push((iou, ti, di));
                }
            }
        }
        candidates.sort_by(|a, b| b.0.total_cmp(&a.0));
        let mut used_t = vec![false; tracks.len()];
        let mut used_d = vec![false; dets.len()];
        let mut pairs = Vec::new();
        for (_, ti, di) in candidates {
            if !used_t[ti] && !used_d[di] {
                used_t[ti] = true;
                used_d[di] = true;
                pairs.push((ti, di));
            }
        }
        pairs
    }

    /// Fallback matching for fast-moving / box-jittering vehicles whose IoU
    /// drops below threshold between frames. Matches by centre distance
    /// relative to average box size.
    fn match_center(
        tracks: &[Track],
        dets: &[&Detection],
        predicted: &[BBox],
        max_dist_ratio: f32,
    ) -> Vec<(usize, usize)> {
        let mut candidates: Vec<(f32, usize, usize)> = Vec::new();
        for (ti, _) in tracks.iter().enumerate() {
            let pb = predicted[ti];
            let (px, py) = (pb.cx(), pb.y + pb.height / 2.0);
            for (di, det) in dets.iter().enumerate() {
                let db = det.bbox;
                let size = ((pb.width + db.width) / 2.0)
                    .max((pb.height + db.height) / 2.0)
                    .max(1.0);
                let dx = db.cx() - px;
                let dy = (db.y + db.height / 2.0) - py;
                let ratio = (dx * dx + dy * dy).sqrt() / size;
                if ratio <= max_dist_ratio {
                    candidates.push((ratio, ti, di));
                }
            }
        }
        candidates.sort_by(|a, b| a.0.total_cmp(&b.0));
        let mut used_t = vec![false; tracks.len()];
        let mut used_d = vec![false; dets.len()];
        let mut pairs = Vec::new();
        for (_, ti, di) in candidates {
            if !used_t[ti] && !used_d[di] {
                used_t[ti] = true;
                used_d[di] = true;
                pairs.push((ti, di));
            }
        }
        pairs
    }

    fn apply(track: &mut Track, det: &Detection, now_ms: i64) {
        let dt = ((now_ms - track.last_seen_ms).max(1) as f32) / 1000.0;
        let vx = (det.bbox.cx() - track.bbox.cx()) / dt;
        let vy = (det.bbox.y2() - track.bbox.y2()) / dt;
        // EMA toward the measured velocity; tracks re-acquired after a gap
        // get the new measurement blended the same way.
        track.vel_x = 0.5 * track.vel_x + 0.5 * vx.clamp(-5000.0, 5000.0);
        track.vel_y = 0.5 * track.vel_y + 0.5 * vy.clamp(-5000.0, 5000.0);
        track.bbox = det.bbox;
        track.votes[Self::class_index(det.class)] += 1;
        track.last_seen_ms = now_ms;
    }

    /// `high` detections are at/above the display confidence, `low` are the
    /// 0.10-ish leftovers ByteTrack's second stage needs. Output includes
    /// every track matched this round (stage 1 or 2) plus brand-new tracks.
    pub fn update(
        &mut self,
        high: &[Detection],
        low: &[Detection],
        now_ms: i64,
    ) -> Vec<TrackedDetection> {
        // Expire by time, not frames.
        self.tracks
            .retain(|t| now_ms - t.last_seen_ms <= self.cfg.max_lost_ms);

        let predicted: Vec<BBox> = self.tracks.iter().map(|t| t.predicted(now_ms)).collect();
        let high_refs: Vec<&Detection> = high.iter().collect();
        let low_refs: Vec<&Detection> = low.iter().collect();

        let stage1 =
            Self::match_stage(&self.tracks, &high_refs, &predicted, self.cfg.iou_threshold);
        let matched_t: std::collections::HashSet<usize> = stage1.iter().map(|&(t, _)| t).collect();
        let matched_high: std::collections::HashSet<usize> =
            stage1.iter().map(|&(_, d)| d).collect();

        // Stage 2: still-unmatched tracks against low-score detections.
        let remaining_idx: Vec<usize> = (0..self.tracks.len())
            .filter(|i| !matched_t.contains(i))
            .collect();
        let remaining_tracks: Vec<Track> = remaining_idx
            .iter()
            .map(|&i| self.tracks[i].clone())
            .collect();
        let remaining_pred: Vec<BBox> = remaining_idx.iter().map(|&i| predicted[i]).collect();
        let stage2_raw = Self::match_stage(
            &remaining_tracks,
            &low_refs,
            &remaining_pred,
            self.cfg.iou_threshold,
        );
        let stage2: Vec<(usize, usize)> = stage2_raw
            .iter()
            .map(|&(t, d)| (remaining_idx[t], d))
            .collect();
        let matched_low: std::collections::HashSet<usize> =
            stage2.iter().map(|&(_, d)| d).collect();

        // Stage 3: centre-distance fallback for unmatched tracks vs unmatched
        // high detections (fast vehicles move too far for IoU between frames).
        let stage2_t: std::collections::HashSet<usize> =
            stage2.iter().map(|&(t, _)| t).collect();
        let unmatched_tracks: Vec<usize> = (0..self.tracks.len())
            .filter(|i| !matched_t.contains(i) && !stage2_t.contains(i))
            .collect();
        let unmatched_high: Vec<usize> = (0..high.len())
            .filter(|i| !matched_high.contains(i))
            .collect();
        let fallback = if unmatched_tracks.is_empty() || unmatched_high.is_empty() {
            Vec::new()
        } else {
            let ft: Vec<Track> = unmatched_tracks.iter().map(|&i| self.tracks[i].clone()).collect();
            let fp: Vec<BBox> = unmatched_tracks.iter().map(|&i| predicted[i]).collect();
            let fd: Vec<&Detection> = unmatched_high.iter().map(|&i| &high[i]).collect();
            Self::match_center(&ft, &fd, &fp, 1.25)
                .into_iter()
                .map(|(t, d)| (unmatched_tracks[t], unmatched_high[d]))
                .collect::<Vec<(usize, usize)>>()
        };
        let matched_high_all: std::collections::HashSet<usize> = matched_high
            .iter()
            .copied()
            .chain(fallback.iter().map(|&(_, d)| d))
            .collect();

        let mut out: Vec<TrackedDetection> = Vec::new();
        let mut matched: Vec<(usize, Detection)> = Vec::new();
        for &(ti, di) in &stage1 {
            matched.push((ti, high[di].clone()));
        }
        for &(ti, di) in &stage2 {
            matched.push((ti, low[di].clone()));
        }
        for &(ti, di) in &fallback {
            matched.push((ti, high[di].clone()));
        }
        for (ti, det) in matched {
            let track = &mut self.tracks[ti];
            Self::apply(track, &det, now_ms);
            out.push(TrackedDetection {
                track_id: track.id,
                class: track.class(),
                confidence: det.confidence,
                bbox: track.bbox,
            });
        }

        // New tracks only from unmatched high detections.
        for (di, det) in high.iter().enumerate() {
            if matched_high_all.contains(&di) {
                continue;
            }
            let mut votes = [0u32; 4];
            votes[Self::class_index(det.class)] = 1;
            let track = Track {
                id: self.next_id,
                bbox: det.bbox,
                vel_x: 0.0,
                vel_y: 0.0,
                votes,
                last_seen_ms: now_ms,
            };
            self.next_id += 1;
            out.push(TrackedDetection {
                track_id: track.id,
                class: track.class(),
                confidence: det.confidence,
                bbox: det.bbox,
            });
            self.tracks.push(track);
        }
        let _ = matched_low;
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cfg() -> TrackingConfig {
        TrackingConfig {
            enabled: true,
            low_score_threshold: 0.10,
            max_lost_ms: 2000,
            iou_threshold: 0.25,
        }
    }
    fn det(class: VehicleClass, conf: f32, x: f32) -> Detection {
        Detection {
            class,
            confidence: conf,
            bbox: BBox::new(x, 100.0, 80.0, 40.0),
        }
    }

    #[test]
    fn keeps_id_across_frames_and_majority_class() {
        let mut tr = Tracker::new(&cfg());
        let a = tr.update(&[det(VehicleClass::Car, 0.9, 0.0)], &[], 0);
        let b = tr.update(&[det(VehicleClass::Truck, 0.85, 10.0)], &[], 100);
        assert_eq!(a[0].track_id, b[0].track_id);
        // 1 car vote vs 1 truck vote: tie keeps first max (car index order wins ties by max_by_key last? just check id stable + class is one of them)
        assert!(matches!(
            b[0].class,
            VehicleClass::Car | VehicleClass::Truck
        ));
        let c = tr.update(&[det(VehicleClass::Car, 0.9, 20.0)], &[], 200);
        assert_eq!(c[0].class, VehicleClass::Car);
    }

    #[test]
    fn low_detections_match_but_never_spawn() {
        let mut tr = Tracker::new(&cfg());
        let a = tr.update(&[det(VehicleClass::Car, 0.9, 0.0)], &[], 0);
        // Only a low detection: matches existing track, keeps id.
        let b = tr.update(&[], &[det(VehicleClass::Car, 0.2, 5.0)], 100);
        assert_eq!(b.len(), 1);
        assert_eq!(b[0].track_id, a[0].track_id);
        // Low detection alone with no track: nothing spawned.
        let mut tr2 = Tracker::new(&cfg());
        assert!(
            tr2.update(&[], &[det(VehicleClass::Car, 0.2, 5.0)], 0)
                .is_empty()
        );
    }

    #[test]
    fn tracks_expire_by_time() {
        let mut tr = Tracker::new(&cfg());
        let a = tr.update(&[det(VehicleClass::Car, 0.9, 0.0)], &[], 0);
        // 3s later (past max_lost_ms) same spot gets a fresh id.
        let b = tr.update(&[det(VehicleClass::Car, 0.9, 0.0)], &[], 3000);
        assert_ne!(a[0].track_id, b[0].track_id);
    }

    #[test]
    fn keeps_id_when_fast_car_iou_drops() {
        let mut tr = Tracker::new(&cfg());
        let a = tr.update(&[det(VehicleClass::Car, 0.9, 0.0)], &[], 0);
        // Shift by 95px in 80ms: IoU ~0.03 (< 0.25) but within 1.25 box widths.
        let b = tr.update(&[det(VehicleClass::Car, 0.85, 95.0)], &[], 80);
        assert_eq!(a[0].track_id, b[0].track_id);
    }

    #[test]
    fn reset_clears_state() {
        let mut tr = Tracker::new(&cfg());
        tr.update(&[det(VehicleClass::Car, 0.9, 0.0)], &[], 0);
        tr.reset();
        let b = tr.update(&[det(VehicleClass::Car, 0.9, 0.0)], &[], 10);
        assert_eq!(b[0].track_id, 1);
    }
}
