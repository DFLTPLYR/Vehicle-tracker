//! Virtual-line counting on the bottom-center point of each tracked box.
//! A crossing counts once per track per line, and only once the point has
//! travelled a dead zone past the line, so jitter around the line cannot
//! double-count or flip the direction.

use std::collections::HashMap;

use crate::types::{CountingLine, TrackedDetection};

#[derive(Debug, Clone)]
pub struct RawCrossing {
    pub line_name: String,
    pub line_id: Option<i64>,
    pub tracking_id: u64,
    pub direction: String,
    pub confidence: f32,
}

#[derive(Debug, Clone)]
struct LineState {
    confirmed_side: i32, // -1 / 0 (unknown) / +1
    counted: bool,
}

#[derive(Default)]
pub struct Counter {
    states: HashMap<(u64, String), LineState>,
    last_seen_ms: HashMap<u64, i64>,
    dead_zone_ratio: f32,
}

impl Counter {
    pub fn new(dead_zone_ratio: f32) -> Self {
        Self {
            dead_zone_ratio,
            ..Default::default()
        }
    }

    pub fn reset(&mut self) {
        self.states.clear();
        self.last_seen_ms.clear();
    }

    /// Forget tracks not seen for `max_lost_ms` so state cannot grow forever
    /// and a recycled id after expiry is not suppressed by an old `counted`.
    pub fn expire(&mut self, now_ms: i64, max_lost_ms: i64) {
        let dead: Vec<u64> = self
            .last_seen_ms
            .iter()
            .filter(|entry| now_ms - *entry.1 > max_lost_ms)
            .map(|entry| *entry.0)
            .collect();
        for id in dead {
            self.last_seen_ms.remove(&id);
            self.states.retain(|(tid, _), _| *tid != id);
        }
    }

    pub fn update(
        &mut self,
        tracks: &[TrackedDetection],
        lines: &[CountingLine],
        frame_w: u32,
        frame_h: u32,
        now_ms: i64,
    ) -> Vec<RawCrossing> {
        let mut events = Vec::new();
        if lines.is_empty() || frame_w == 0 || frame_h == 0 {
            return events;
        }
        let dead_zone_px = self.dead_zone_ratio * frame_h as f32;

        for track in tracks {
            self.last_seen_ms.insert(track.track_id, now_ms);
            // Bottom-center point, in pixels.
            let px = track.bbox.cx();
            let py = track.bbox.y2().min(frame_h as f32);

            for line in lines {
                let x1 = line.x1 * frame_w as f32;
                let y1 = line.y1 * frame_h as f32;
                let x2 = line.x2 * frame_w as f32;
                let y2 = line.y2 * frame_h as f32;
                let dx = x2 - x1;
                let dy = y2 - y1;
                let len = (dx * dx + dy * dy).sqrt().max(1e-6);
                let cross = dx * (py - y1) - dy * (px - x1);
                let dist = cross.abs() / len;
                let side = if cross > 0.0 {
                    1
                } else if cross < 0.0 {
                    -1
                } else {
                    0
                };

                let key = (track.track_id, line.name.clone());
                let st = self.states.entry(key).or_insert(LineState {
                    confirmed_side: 0,
                    counted: false,
                });

                if st.confirmed_side == 0 {
                    if dist > dead_zone_px {
                        st.confirmed_side = side;
                    }
                } else if side != st.confirmed_side && side != 0 && dist > dead_zone_px {
                    // Point has crossed and travelled the dead zone beyond the line.
                    if !st.counted {
                        st.counted = true;
                        events.push(RawCrossing {
                            line_name: line.name.clone(),
                            line_id: line.id,
                            tracking_id: track.track_id,
                            direction: if side > 0 {
                                "forward".into()
                            } else {
                                "reverse".into()
                            },
                            confidence: track.confidence,
                        });
                    }
                    st.confirmed_side = side;
                }
                // Points inside the dead-zone band change nothing: this is
                // what stops jitter oscillation from counting / rearming.
            }
        }
        events
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::{BBox, VehicleClass};

    fn line() -> CountingLine {
        // Horizontal line across the middle, left -> right. Cross product is
        // +dy*(py-y1) with dx>0, dy=0 => side +1 when below the line.
        CountingLine {
            id: Some(7),
            camera_id: "camera-01".into(),
            name: "main".into(),
            x1: 0.0,
            y1: 0.5,
            x2: 1.0,
            y2: 0.5,
        }
    }
    fn track(id: u64, bottom_y: f32) -> TrackedDetection {
        // bbox bottom edge at bottom_y, on a 1000x1000 frame.
        TrackedDetection {
            track_id: id,
            class: VehicleClass::Car,
            confidence: 0.9,
            bbox: BBox::new(400.0, bottom_y - 50.0, 100.0, 50.0),
        }
    }

    #[test]
    fn counts_once_after_dead_zone() {
        let mut c = Counter::new(0.02); // 20px on a 1000px frame
        let lines = [line()];
        assert!(
            c.update(&[track(1, 300.0)], &lines, 1000, 1000, 0)
                .is_empty()
        ); // above, side -
        assert!(
            c.update(&[track(1, 505.0)], &lines, 1000, 1000, 100)
                .is_empty()
        ); // in band
        assert!(
            c.update(&[track(1, 490.0)], &lines, 1000, 1000, 200)
                .is_empty()
        ); // jitter back in band
        let ev = c.update(&[track(1, 540.0)], &lines, 1000, 1000, 300); // past band below
        assert_eq!(ev.len(), 1);
        assert_eq!(ev[0].direction, "forward"); // above -> below a left-to-right line
        assert_eq!(ev[0].line_id, Some(7));
        // Crossing back up later does not recount (once per track per line).
        assert!(
            c.update(&[track(1, 460.0)], &lines, 1000, 1000, 400)
                .is_empty()
        );
        assert!(
            c.update(&[track(1, 300.0)], &lines, 1000, 1000, 500)
                .is_empty()
        );
    }

    #[test]
    fn reverse_direction_and_distinct_tracks() {
        let mut c = Counter::new(0.02);
        let lines = [line()];
        // Track 2 starts below, ends above -> reverse.
        assert!(
            c.update(&[track(2, 700.0)], &lines, 1000, 1000, 0)
                .is_empty()
        );
        let ev = c.update(&[track(2, 400.0)], &lines, 1000, 1000, 100);
        assert_eq!(ev.len(), 1);
        assert_eq!(ev[0].direction, "reverse");
    }

    #[test]
    fn expiry_forgets_counted() {
        let mut c = Counter::new(0.02);
        let lines = [line()];
        c.update(&[track(3, 300.0)], &lines, 1000, 1000, 0);
        assert_eq!(
            c.update(&[track(3, 600.0)], &lines, 1000, 1000, 100).len(),
            1
        );
        c.expire(10_000, 2_000);
        // Same id recycled by a fresh tracker session usage: may count again.
        c.update(&[track(3, 300.0)], &lines, 1000, 1000, 10_100);
        assert_eq!(
            c.update(&[track(3, 600.0)], &lines, 1000, 1000, 10_200)
                .len(),
            1
        );
    }
}
