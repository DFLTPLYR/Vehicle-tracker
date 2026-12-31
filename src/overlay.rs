//! Pure-Rust overlay: box + label drawing on a BGR buffer and JPEG encoding.
//! Labels use a tiny 3x5 bitmap font covering exactly what labels need
//! (vehicle class names, track ids, percentages, FPS header).

use std::io::Cursor;

use image::{DynamicImage, ImageFormat};

use crate::types::{CountingLine, TrackedDetection};

const SCALE: usize = 2; // font pixel size
const GLYPH_W: usize = 3;
const GLYPH_H: usize = 5;

fn glyph(c: char) -> [&'static str; 5] {
    match c {
        'A' => [".#.", "#.#", "###", "#.#", "#.#"],
        'B' => ["##.", "#.#", "##.", "#.#", "##."],
        'C' => [".##", "#..", "#..", "#..", ".##"],
        'E' => ["###", "#..", "##.", "#..", "###"],
        'G' => [".##", "#..", "#.#", "#.#", ".##"],
        'I' => ["###", ".#.", ".#.", ".#.", "###"],
        'K' => ["#.#", "#.#", "##.", "#.#", "#.#"],
        'L' => ["#..", "#..", "#..", "#..", "###"],
        'M' => ["#.#", "###", "#.#", "#.#", "#.#"],
        'N' => ["#.#", "###", "###", "#.#", "#.#"],
        'O' => [".#.", "#.#", "#.#", "#.#", ".#."],
        'R' => ["##.", "#.#", "##.", "#.#", "#.#"],
        'S' => [".##", "#..", ".#.", "..#", "##."],
        'T' => ["###", ".#.", ".#.", ".#.", ".#."],
        'U' => ["#.#", "#.#", "#.#", "#.#", "###"],
        'Y' => ["#.#", "#.#", ".#.", ".#.", ".#."],
        '0' => ["###", "#.#", "#.#", "#.#", "###"],
        '1' => [".#.", "##.", ".#.", ".#.", "###"],
        '2' => ["##.", "..#", ".#.", "#..", "###"],
        '3' => ["##.", "..#", ".##", "..#", "##."],
        '4' => ["#.#", "#.#", "###", "..#", "..#"],
        '5' => ["###", "#..", "##.", "..#", "##."],
        '6' => [".##", "#..", "##.", "#.#", ".#."],
        '7' => ["###", "..#", ".#.", ".#.", ".#."],
        '8' => [".#.", "#.#", ".#.", "#.#", ".#."],
        '9' => [".#.", "#.#", ".##", "..#", "##."],
        '%' => ["#.#", "..#", ".#.", "#..", "#.#"],
        '.' => ["...", "...", "...", "...", ".#."],
        '-' => ["...", "...", "###", "...", "..."],
        _ => ["...", "...", "...", "...", "..."],
    }
}

fn set_px(data: &mut [u8], w: u32, h: u32, x: i32, y: i32, color: [u8; 3]) {
    if x < 0 || y < 0 || x >= w as i32 || y >= h as i32 {
        return;
    }
    let i = ((y as u32 * w + x as u32) * 3) as usize;
    if i + 2 < data.len() {
        data[i] = color[0];
        data[i + 1] = color[1];
        data[i + 2] = color[2];
    }
}

fn fill_rect(data: &mut [u8], w: u32, h: u32, x: i32, y: i32, rw: i32, rh: i32, color: [u8; 3]) {
    for yy in y..y + rh {
        for xx in x..x + rw {
            set_px(data, w, h, xx, yy, color);
        }
    }
}

fn stroke_rect(
    data: &mut [u8],
    w: u32,
    h: u32,
    x: i32,
    y: i32,
    rw: i32,
    rh: i32,
    color: [u8; 3],
    thickness: i32,
) {
    fill_rect(data, w, h, x, y, rw, thickness, color);
    fill_rect(data, w, h, x, y + rh - thickness, rw, thickness, color);
    fill_rect(data, w, h, x, y, thickness, rh, color);
    fill_rect(data, w, h, x + rw - thickness, y, thickness, rh, color);
}

fn draw_text(data: &mut [u8], w: u32, h: u32, mut x: i32, y: i32, text: &str, color: [u8; 3]) {
    for ch in text.chars() {
        let g = glyph(ch.to_ascii_uppercase());
        for (row, line) in g.iter().enumerate() {
            for (col, px) in line.chars().enumerate() {
                if px == '#' {
                    fill_rect(
                        data,
                        w,
                        h,
                        x + (col * SCALE) as i32,
                        y + (row * SCALE) as i32,
                        SCALE as i32,
                        SCALE as i32,
                        color,
                    );
                }
            }
        }
        x += ((GLYPH_W + 1) * SCALE) as i32;
    }
    let _ = (GLYPH_H, w, h);
}

fn text_width(text: &str) -> i32 {
    if text.is_empty() {
        0
    } else {
        (text.chars().count() as i32 * ((GLYPH_W + 1) * SCALE) as i32) - SCALE as i32
    }
}

/// Draw detections (with labels) and counting lines onto a BGR frame.
pub fn draw_overlay(
    data: &mut [u8],
    width: u32,
    height: u32,
    detections: &[TrackedDetection],
    lines: &[CountingLine],
    show_lines: bool,
    header: &str,
) {
    // Counting lines first (magenta, 2px).
    if show_lines {
        for line in lines {
            let x1 = line.x1 * width as f32;
            let y1 = line.y1 * height as f32;
            let x2 = line.x2 * width as f32;
            let y2 = line.y2 * height as f32;
            let steps = (((x2 - x1).abs()).max((y2 - y1).abs()) as i32).max(1);
            for i in 0..=steps {
                let t = i as f32 / steps as f32;
                let x = (x1 + (x2 - x1) * t) as i32;
                let y = (y1 + (y2 - y1) * t) as i32;
                fill_rect(data, width, height, x, y, 2, 2, [255, 0, 255]);
            }
        }
    }

    for det in detections {
        let color = det.class.color();
        let x = det.bbox.x as i32;
        let y = det.bbox.y as i32;
        let bw = det.bbox.width as i32;
        let bh = det.bbox.height as i32;
        if bw <= 0 || bh <= 0 {
            continue;
        }
        stroke_rect(data, width, height, x, y, bw, bh, color, 3);

        let label = format!(
            "{} {} {}%",
            det.class.name().to_ascii_uppercase(),
            det.track_id,
            (det.confidence * 100.0).round() as i32
        );
        let tw = text_width(&label);
        let th = (GLYPH_H * SCALE) as i32 + 4;
        let lx = x.clamp(0, (width as i32 - tw).max(0));
        let ly = if y - th >= 0 {
            y - th
        } else {
            (y + 3).clamp(0, (height as i32 - th).max(0))
        };
        fill_rect(data, width, height, lx, ly, tw + 4, th, color);
        draw_text(data, width, height, lx + 2, ly + 2, &label, [0, 0, 0]);
    }

    if !header.is_empty() {
        let tw = text_width(header);
        fill_rect(
            data,
            width,
            height,
            0,
            0,
            tw + 6,
            (GLYPH_H * SCALE) as i32 + 6,
            [30, 30, 30],
        );
        draw_text(data, width, height, 3, 3, header, [255, 255, 255]);
    }
}

/// Encode a BGR buffer as JPEG bytes.
pub fn encode_jpeg(bgr: &[u8], width: u32, height: u32) -> Result<Vec<u8>, String> {
    let mut rgb = vec![0u8; (width * height * 3) as usize];
    if rgb.len() != bgr.len() {
        // Tolerate a short/long buffer by converting what overlaps.
        rgb.resize(bgr.len().min(rgb.len()), 0);
    }
    let n = (rgb.len() / 3).min(bgr.len() / 3);
    for i in 0..n {
        rgb[i * 3] = bgr[i * 3 + 2];
        rgb[i * 3 + 1] = bgr[i * 3 + 1];
        rgb[i * 3 + 2] = bgr[i * 3];
    }
    let img = image::ImageBuffer::from_raw(width, height, rgb).ok_or("invalid image buffer")?;
    let mut out = Cursor::new(Vec::new());
    DynamicImage::ImageRgb8(img)
        .write_to(&mut out, ImageFormat::Jpeg)
        .map_err(|e| e.to_string())?;
    Ok(out.into_inner())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::{BBox, VehicleClass};

    #[test]
    fn draws_and_encodes_jpeg() {
        let (w, h) = (160u32, 120u32);
        let mut data = vec![60u8; (w * h * 3) as usize];
        let det = TrackedDetection {
            track_id: 3,
            class: VehicleClass::Car,
            confidence: 0.94,
            bbox: BBox::new(20.0, 30.0, 80.0, 50.0),
        };
        draw_overlay(&mut data, w, h, &[det], &[], true, "FPS 5 12MS");
        let jpeg = encode_jpeg(&data, w, h).unwrap();
        assert!(jpeg.len() > 200, "jpeg too small: {}", jpeg.len());
        assert_eq!(&jpeg[0..2], &[0xFF, 0xD8]); // JPEG SOI marker
    }
}
