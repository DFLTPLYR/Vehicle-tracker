use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum VehicleClass {
    Car,
    Motorcycle,
    Bus,
    Truck,
}

impl VehicleClass {
    pub fn from_coco(id: usize) -> Option<Self> {
        Some(match id {
            2 => Self::Car,
            3 => Self::Motorcycle,
            5 => Self::Bus,
            7 => Self::Truck,
            _ => return None,
        })
    }
    pub fn name(self) -> &'static str {
        match self {
            Self::Car => "car",
            Self::Motorcycle => "motorcycle",
            Self::Bus => "bus",
            Self::Truck => "truck",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        Some(match s.to_ascii_lowercase().as_str() {
            "car" => Self::Car,
            "motorcycle" | "motorbike" => Self::Motorcycle,
            "bus" => Self::Bus,
            "truck" => Self::Truck,
            _ => return None,
        })
    }
    pub fn all() -> [Self; 4] {
        [Self::Car, Self::Motorcycle, Self::Bus, Self::Truck]
    }
    /// BGR color used on the preview.
    pub fn color(self) -> [u8; 3] {
        match self {
            Self::Car => [0, 220, 0],
            Self::Motorcycle => [0, 220, 220],
            Self::Bus => [220, 160, 0],
            Self::Truck => [220, 0, 220],
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct BBox {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
}

impl BBox {
    pub fn new(x: f32, y: f32, width: f32, height: f32) -> Self {
        Self {
            x,
            y,
            width,
            height,
        }
    }
    pub fn x2(&self) -> f32 {
        self.x + self.width
    }
    pub fn y2(&self) -> f32 {
        self.y + self.height
    }
    pub fn cx(&self) -> f32 {
        self.x + self.width / 2.0
    }
    pub fn area(&self) -> f32 {
        (self.width * self.height).max(0.0)
    }
    pub fn iou(&self, other: &Self) -> f32 {
        let x1 = self.x.max(other.x);
        let y1 = self.y.max(other.y);
        let x2 = self.x2().min(other.x2());
        let y2 = self.y2().min(other.y2());
        let inter = ((x2 - x1).max(0.0) * (y2 - y1).max(0.0)) as f32;
        let union = self.area() + other.area() - inter;
        if union <= 0.0 { 0.0 } else { inter / union }
    }
    pub fn clamped(&self, frame_w: u32, frame_h: u32) -> Self {
        let fw = frame_w as f32;
        let fh = frame_h as f32;
        let x = self.x.clamp(0.0, fw);
        let y = self.y.clamp(0.0, fh);
        Self {
            x,
            y,
            width: (self.x2().min(fw) - x).max(0.0),
            height: (self.y2().min(fh) - y).max(0.0),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Detection {
    #[serde(rename = "class")]
    pub class: VehicleClass,
    pub confidence: f32,
    pub bbox: BBox,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TrackedDetection {
    pub track_id: u64,
    #[serde(rename = "class")]
    pub class: VehicleClass,
    pub confidence: f32,
    pub bbox: BBox,
}

/// Counting line; coordinates are relative to frame size (0.0–1.0).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CountingLine {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<i64>,
    #[serde(default)]
    pub camera_id: String,
    pub name: String,
    pub x1: f32,
    pub y1: f32,
    pub x2: f32,
    pub y2: f32,
}

impl CountingLine {
    pub fn validate(&self) -> Result<(), String> {
        if self.name.trim().is_empty() {
            return Err("line name must not be empty".into());
        }
        for v in [self.x1, self.y1, self.x2, self.y2] {
            if !v.is_finite() || !(0.0..=1.0).contains(&v) {
                return Err("line coordinates must be within 0.0..=1.0".into());
            }
        }
        if (self.x1 - self.x2).abs() < 1e-6 && (self.y1 - self.y2).abs() < 1e-6 {
            return Err("line endpoints must differ".into());
        }
        Ok(())
    }
}

/// Normalized rectangle (0..1) where detections are counted. Cars whose
/// bottom-center point falls outside are ignored.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FocusRegion {
    pub x1: f32,
    pub y1: f32,
    pub x2: f32,
    pub y2: f32,
}

impl FocusRegion {
    /// Orders the corners so x1 <= x2 and y1 <= y2.
    pub fn normalized(mut self) -> Self {
        if self.x1 > self.x2 {
            std::mem::swap(&mut self.x1, &mut self.x2);
        }
        if self.y1 > self.y2 {
            std::mem::swap(&mut self.y1, &mut self.y2);
        }
        self
    }

    pub fn validate(&self) -> Result<(), String> {
        for v in [self.x1, self.y1, self.x2, self.y2] {
            if !v.is_finite() || !(0.0..=1.0).contains(&v) {
                return Err("focus coordinates must be within 0.0..=1.0".into());
            }
        }
        if self.x2 - self.x1 < 0.01 || self.y2 - self.y1 < 0.01 {
            return Err("focus area must not be empty".into());
        }
        Ok(())
    }

    pub fn contains(&self, x: f32, y: f32) -> bool {
        x >= self.x1 && x <= self.x2 && y >= self.y1 && y <= self.y2
    }
}

/// One decoded BGR frame travelling through the pipeline.
pub struct Frame {
    pub seq: u64,
    pub generation: u64,
    pub width: u32,
    pub height: u32,
    pub data: Vec<u8>, // BGR24, row-major
    pub captured_at: DateTime<Utc>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DetectionResult {
    pub camera_id: String,
    pub frame_timestamp: DateTime<Utc>,
    pub frame_seq: u64,
    pub frame_width: u32,
    pub frame_height: u32,
    pub detections: Vec<TrackedDetection>,
    pub inference_ms: f32,
    pub fps: f32,
}

#[derive(Debug, Clone)]
pub struct CrossingEvent {
    pub camera_id: String,
    pub line_id: Option<i64>,
    pub line_name: String,
    pub session_id: String,
    pub tracking_id: u64,
    pub vehicle_class: VehicleClass,
    /// "forward" = crossing in the direction of the line's left normal
    /// (from the right side of the directed line to its left side), else "reverse".
    pub direction: String,
    pub confidence: f32,
    pub occurred_at: DateTime<Utc>,
}

/// Strip any password from a URL so it can be logged / returned by the API.
pub fn redact_url(url: &str) -> String {
    let Some(scheme_end) = url.find("://") else {
        return url.to_string();
    };
    let rest = &url[scheme_end + 3..];
    let Some(at) = rest.find('@') else {
        return url.to_string();
    };
    let authority = url[scheme_end + 3..scheme_end + 3 + at].to_string();
    let user = authority.split(':').next().unwrap_or("");
    let mut out = url[..scheme_end + 3].to_string();
    out.push_str(user);
    out.push_str(":***@");
    out.push_str(&url[scheme_end + 3 + at + 1..]);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn redacts_passwords() {
        assert_eq!(
            redact_url("rtsp://admin:secret@127.0.0.1:8554/phone/stream"),
            "rtsp://admin:***@127.0.0.1:8554/phone/stream"
        );
        assert_eq!(
            redact_url("rtsp://127.0.0.1:8554/x"),
            "rtsp://127.0.0.1:8554/x"
        );
        assert_eq!(redact_url("/tmp/clip.mp4"), "/tmp/clip.mp4");
    }

    #[test]
    fn focus_region_normalizes_validates_and_contains() {
        let f = FocusRegion {
            x1: 0.8,
            y1: 0.6,
            x2: 0.2,
            y2: 0.1,
        }
        .normalized();
        assert_eq!((f.x1, f.y1, f.x2, f.y2), (0.2, 0.1, 0.8, 0.6));
        assert!(f.validate().is_ok());
        assert!(f.contains(0.5, 0.3));
        assert!(!f.contains(0.9, 0.3));
        assert!(FocusRegion { x1: 0.5, y1: 0.5, x2: 0.5, y2: 0.9 }.validate().is_err());
        assert!(FocusRegion { x1: -0.1, y1: 0.0, x2: 0.5, y2: 0.5 }.validate().is_err());
    }

    #[test]
    fn iou_and_clamp() {
        let a = BBox::new(0.0, 0.0, 10.0, 10.0);
        let b = BBox::new(0.0, 0.0, 10.0, 10.0);
        assert!((a.iou(&b) - 1.0).abs() < 1e-6);
        assert_eq!(a.iou(&BBox::new(100.0, 100.0, 5.0, 5.0)), 0.0);
        let c = BBox::new(-5.0, 90.0, 20.0, 30.0).clamped(100, 100);
        assert_eq!((c.x, c.y, c.width, c.height), (0.0, 90.0, 15.0, 10.0));
    }

    #[test]
    fn line_validation() {
        let ok = CountingLine {
            id: None,
            camera_id: String::new(),
            name: "main".into(),
            x1: 0.0,
            y1: 0.5,
            x2: 1.0,
            y2: 0.5,
        };
        assert!(ok.validate().is_ok());
        let bad = CountingLine {
            x1: 1.0,
            x2: 1.0,
            ..ok.clone()
        };
        assert!(bad.validate().is_err());
    }
}
