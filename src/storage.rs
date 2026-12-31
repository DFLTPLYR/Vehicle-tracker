//! SQLite storage (rusqlite, bundled). Tables mirror the plan's PostgreSQL
//! schema; bucket math uses a fixed +08:00 offset (Asia/Manila has no DST).

use std::sync::Mutex;

use anyhow::{Context, Result};
use chrono::{DateTime, FixedOffset, TimeZone, Utc};
use rusqlite::{Connection, params};

use crate::types::{CountingLine, CrossingEvent};

pub struct Storage {
    conn: Mutex<Connection>,
}

fn manila() -> FixedOffset {
    FixedOffset::east_opt(8 * 3600).unwrap()
}

/// Truncate `ts` to its hour/day/month bucket in Asia/Manila (+08), formatted with offset.
pub fn bucket_start(ts: DateTime<Utc>, period: &str) -> String {
    let local = ts.with_timezone(&manila());
    let bucket = if period == "month" {
        manila()
            .with_ymd_and_hms(local.year(), local.month(), 1, 0, 0, 0)
            .single()
    } else if period == "day" {
        manila()
            .with_ymd_and_hms(local.year(), local.month(), local.day(), 0, 0, 0)
            .single()
    } else {
        manila()
            .with_ymd_and_hms(local.year(), local.month(), local.day(), local.hour(), 0, 0)
            .single()
    };
    bucket
        .map(|b| b.format("%Y-%m-%dT%H:%M:%S+08:00").to_string())
        .unwrap_or_else(|| ts.format("%Y-%m-%dT%H:00:00+00:00").to_string())
}

use chrono::Datelike as _;
use chrono::Timelike as _;

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS cameras (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    source_url TEXT NOT NULL,
    source_type TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'stopped',
    created_at TEXT NOT NULL DEFAULT (datetime('now'))
);
CREATE TABLE IF NOT EXISTS counting_lines (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    camera_id TEXT NOT NULL REFERENCES cameras(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    x1 REAL NOT NULL, y1 REAL NOT NULL, x2 REAL NOT NULL, y2 REAL NOT NULL,
    UNIQUE(camera_id, name)
);
CREATE TABLE IF NOT EXISTS crossing_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    camera_id TEXT NOT NULL,
    line_id INTEGER,
    line_name TEXT NOT NULL,
    session_id TEXT NOT NULL,
    tracking_id INTEGER NOT NULL,
    vehicle_class TEXT NOT NULL,
    direction TEXT NOT NULL,
    confidence REAL NOT NULL,
    occurred_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_events_camera_time ON crossing_events(camera_id, occurred_at);
CREATE TABLE IF NOT EXISTS vehicle_counts (
    camera_id TEXT NOT NULL,
    line_id INTEGER NOT NULL DEFAULT 0,
    line_name TEXT NOT NULL,
    vehicle_class TEXT NOT NULL,
    direction TEXT NOT NULL,
    period TEXT NOT NULL,
    bucket_start TEXT NOT NULL,
    count INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (camera_id, line_id, line_name, vehicle_class, direction, period, bucket_start)
);
";

impl Storage {
    pub fn open(path: &str) -> Result<Self> {
        if let Some(parent) = std::path::Path::new(path).parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)
                    .with_context(|| format!("creating db dir {parent:?}"))?;
            }
        }
        let conn = Connection::open(path).with_context(|| format!("opening database {path}"))?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "foreign_keys", "ON")?;
        conn.execute_batch(SCHEMA).context("creating schema")?;
        // Backfill monthly buckets for databases created before "month" existed.
        conn.execute_batch(
            "INSERT INTO vehicle_counts
                (camera_id, line_id, line_name, vehicle_class, direction, period, bucket_start, count)
             SELECT camera_id, line_id, line_name, vehicle_class, direction, 'month',
                    substr(bucket_start, 1, 7) || '-01T00:00:00+08:00', SUM(count)
             FROM vehicle_counts WHERE period='hour'
             GROUP BY camera_id, line_id, line_name, vehicle_class, direction, substr(bucket_start, 1, 7)
             ON CONFLICT(camera_id, line_id, line_name, vehicle_class, direction, period, bucket_start)
             DO UPDATE SET count=excluded.count",
        )?;
        Ok(Self {
            conn: Mutex::new(conn),
        })
    }

    pub fn upsert_camera(
        &self,
        id: &str,
        name: &str,
        url: &str,
        source_type: &str,
        status: &str,
    ) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "INSERT INTO cameras (id, name, source_url, source_type, status) VALUES (?1,?2,?3,?4,?5)
             ON CONFLICT(id) DO UPDATE SET name=?2, source_url=?3, source_type=?4, status=?5",
            params![id, name, url, source_type, status],
        )?;
        Ok(())
    }

    pub fn set_camera_status(&self, id: &str, status: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute(
            "UPDATE cameras SET status=?1 WHERE id=?2",
            params![status, id],
        )?;
        Ok(())
    }

    pub fn delete_camera(&self, id: &str) -> Result<()> {
        let conn = self.conn.lock().unwrap();
        conn.execute("DELETE FROM counting_lines WHERE camera_id=?1", params![id])?;
        conn.execute("DELETE FROM cameras WHERE id=?1", params![id])?;
        Ok(())
    }

    /// Replace a camera's lines, returning them with database ids assigned.
    pub fn save_lines(&self, camera_id: &str, lines: &[CountingLine]) -> Result<Vec<CountingLine>> {
        let mut conn = self.conn.lock().unwrap();
        let tx = conn.transaction()?;
        tx.execute(
            "DELETE FROM counting_lines WHERE camera_id=?1",
            params![camera_id],
        )?;
        let mut out = Vec::with_capacity(lines.len());
        for line in lines {
            tx.execute(
                "INSERT INTO counting_lines (camera_id, name, x1, y1, x2, y2) VALUES (?1,?2,?3,?4,?5,?6)",
                params![camera_id, line.name, line.x1, line.y1, line.x2, line.y2],
            )?;
            let id = tx.last_insert_rowid();
            out.push(CountingLine {
                id: Some(id),
                camera_id: camera_id.to_string(),
                ..line.clone()
            });
        }
        tx.commit()?;
        Ok(out)
    }

    pub fn load_lines(&self, camera_id: &str) -> Result<Vec<CountingLine>> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare(
            "SELECT id, name, x1, y1, x2, y2 FROM counting_lines WHERE camera_id=?1 ORDER BY id",
        )?;
        let rows = stmt.query_map(params![camera_id], |r| {
            Ok(CountingLine {
                id: Some(r.get(0)?),
                camera_id: camera_id.to_string(),
                name: r.get(1)?,
                x1: r.get(2)?,
                y1: r.get(3)?,
                x2: r.get(4)?,
                y2: r.get(5)?,
            })
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn insert_crossing(&self, ev: &CrossingEvent) -> Result<()> {
        let mut conn = self.conn.lock().unwrap();
        let tx = conn.transaction()?;
        tx.execute(
            "INSERT INTO crossing_events (camera_id, line_id, line_name, session_id, tracking_id, vehicle_class, direction, confidence, occurred_at)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)",
            params![
                ev.camera_id, ev.line_id, ev.line_name, ev.session_id, ev.tracking_id,
                ev.vehicle_class.name(), ev.direction, ev.confidence,
                ev.occurred_at.to_rfc3339(),
            ],
        )?;
        for period in ["hour", "day", "month"] {
            tx.execute(
                "INSERT INTO vehicle_counts (camera_id, line_id, line_name, vehicle_class, direction, period, bucket_start, count)
                 VALUES (?1,?2,?3,?4,?5,?6,?7,1)
                 ON CONFLICT(camera_id, line_id, line_name, vehicle_class, direction, period, bucket_start)
                 DO UPDATE SET count = count + 1",
                params![
                    ev.camera_id, ev.line_id.unwrap_or(0), ev.line_name,
                    ev.vehicle_class.name(), ev.direction, period, bucket_start(ev.occurred_at, period),
                ],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    pub fn counts(
        &self,
        camera_id: &str,
        period: &str,
        direction: Option<&str>,
        line_id: Option<i64>,
        from: Option<&str>,
        to: Option<&str>,
    ) -> Result<Vec<(String, String, String, i64, String, i64)>> {
        // (bucket_start, direction, vehicle_class, count, line_name, line_id)
        let conn = self.conn.lock().unwrap();
        let mut sql = String::from(
            "SELECT bucket_start, direction, vehicle_class, SUM(count), line_name, line_id FROM vehicle_counts
             WHERE camera_id=?1 AND period=?2",
        );
        let mut values: Vec<rusqlite::types::Value> = vec![
            rusqlite::types::Value::Text(camera_id.to_string()),
            rusqlite::types::Value::Text(period.to_string()),
        ];
        if let Some(d) = direction {
            values.push(rusqlite::types::Value::Text(d.to_string()));
            sql.push_str(&format!(" AND direction=?{}", values.len()));
        }
        if let Some(l) = line_id {
            values.push(rusqlite::types::Value::Integer(l));
            sql.push_str(&format!(" AND line_id=?{}", values.len()));
        }
        if let Some(f) = from {
            values.push(rusqlite::types::Value::Text(f.to_string()));
            sql.push_str(&format!(" AND bucket_start>=?{}", values.len()));
        }
        if let Some(t) = to {
            values.push(rusqlite::types::Value::Text(t.to_string()));
            sql.push_str(&format!(" AND bucket_start<=?{}", values.len()));
        }
        sql.push_str(" GROUP BY bucket_start, direction, vehicle_class ORDER BY bucket_start");
        let mut stmt = conn.prepare(&sql)?;
        let rows = stmt.query_map(rusqlite::params_from_iter(values.iter()), |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, i64>(3)?,
                r.get::<_, String>(4)?,
                r.get::<_, i64>(5)?,
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn events(
        &self,
        camera_id: Option<&str>,
        class: Option<&str>,
        direction: Option<&str>,
        from: Option<&str>,
        to: Option<&str>,
        limit: i64,
        offset: i64,
    ) -> Result<Vec<serde_json::Value>> {
        let conn = self.conn.lock().unwrap();
        let mut sql = String::from(
            "SELECT id, camera_id, line_id, line_name, session_id, tracking_id, vehicle_class, direction, confidence, occurred_at
             FROM crossing_events WHERE 1=1",
        );
        let mut values: Vec<rusqlite::types::Value> = Vec::new();
        let push = |sql: &mut String,
                    values: &mut Vec<rusqlite::types::Value>,
                    clause: &str,
                    v: rusqlite::types::Value| {
            values.push(v);
            sql.push_str(&format!(" AND {clause}=?{}", values.len()));
        };
        if let Some(c) = camera_id {
            push(
                &mut sql,
                &mut values,
                "camera_id",
                rusqlite::types::Value::Text(c.to_string()),
            );
        }
        if let Some(c) = class {
            push(
                &mut sql,
                &mut values,
                "vehicle_class",
                rusqlite::types::Value::Text(c.to_string()),
            );
        }
        if let Some(d) = direction {
            push(
                &mut sql,
                &mut values,
                "direction",
                rusqlite::types::Value::Text(d.to_string()),
            );
        }
        if let Some(f) = from {
            values.push(rusqlite::types::Value::Text(f.to_string()));
            sql.push_str(&format!(" AND occurred_at>=?{}", values.len()));
        }
        if let Some(t) = to {
            values.push(rusqlite::types::Value::Text(t.to_string()));
            sql.push_str(&format!(" AND occurred_at<=?{}", values.len()));
        }
        sql.push_str(" ORDER BY occurred_at DESC, id DESC");
        values.push(rusqlite::types::Value::Integer(limit));
        sql.push_str(&format!(" LIMIT ?{}", values.len()));
        values.push(rusqlite::types::Value::Integer(offset));
        sql.push_str(&format!(" OFFSET ?{}", values.len()));

        let mut stmt = conn.prepare(&sql)?;
        let rows = stmt.query_map(rusqlite::params_from_iter(values.iter()), |r| {
            Ok(serde_json::json!({
                "id": r.get::<_, i64>(0)?,
                "camera_id": r.get::<_, String>(1)?,
                "line_id": r.get::<_, Option<i64>>(2)?,
                "line_name": r.get::<_, String>(3)?,
                "session_id": r.get::<_, String>(4)?,
                "tracking_id": r.get::<_, i64>(5)?,
                "class": r.get::<_, String>(6)?,
                "direction": r.get::<_, String>(7)?,
                "confidence": r.get::<_, f64>(8)?,
                "occurred_at": r.get::<_, String>(9)?,
            }))
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::VehicleClass;

    #[test]
    fn bucket_math_manila() {
        // 2026-12-31T05:30Z = 13:30 in Manila (+08).
        let ts = Utc.with_ymd_and_hms(2026, 12, 31, 5, 30, 0).unwrap();
        assert_eq!(bucket_start(ts, "hour"), "2026-12-31T13:00:00+08:00");
        assert_eq!(bucket_start(ts, "day"), "2026-12-31T00:00:00+08:00");
        assert_eq!(bucket_start(ts, "month"), "2026-12-01T00:00:00+08:00");
        // 2026-12-31T17:00Z = 2027-01-01 01:00 in Manila.
        let ts2 = Utc.with_ymd_and_hms(2026, 12, 31, 17, 0, 0).unwrap();
        assert_eq!(bucket_start(ts2, "day"), "2027-01-01T00:00:00+08:00");
        assert_eq!(bucket_start(ts2, "month"), "2027-01-01T00:00:00+08:00");
    }

    #[test]
    fn crossings_persist_and_aggregate() {
        let storage = Storage::open(":memory:").unwrap();
        storage
            .upsert_camera("camera-01", "Cam", "rtsp://127.0.0.1/x", "rtsp", "running")
            .unwrap();
        let lines = storage
            .save_lines(
                "camera-01",
                &[CountingLine {
                    id: None,
                    camera_id: String::new(),
                    name: "main".into(),
                    x1: 0.0,
                    y1: 0.5,
                    x2: 1.0,
                    y2: 0.5,
                }],
            )
            .unwrap();
        let ev = |id: u64, class: VehicleClass, hour: u32| CrossingEvent {
            camera_id: "camera-01".into(),
            line_id: lines[0].id,
            line_name: "main".into(),
            session_id: "s1".into(),
            tracking_id: id,
            vehicle_class: class,
            direction: "forward".into(),
            confidence: 0.9,
            occurred_at: Utc.with_ymd_and_hms(2026, 12, 31, hour, 15, 0).unwrap(),
        };
        storage
            .insert_crossing(&ev(1, VehicleClass::Car, 5))
            .unwrap();
        storage
            .insert_crossing(&ev(2, VehicleClass::Car, 5))
            .unwrap();
        storage
            .insert_crossing(&ev(3, VehicleClass::Motorcycle, 6))
            .unwrap();

        let hours = storage
            .counts("camera-01", "hour", None, None, None, None)
            .unwrap();
        assert_eq!(hours.len(), 2);
        assert_eq!(hours[0].2, "car");
        assert_eq!(hours[0].3, 2);

        let days = storage
            .counts("camera-01", "day", None, None, None, None)
            .unwrap();
        assert_eq!(days.len(), 2);

        let months = storage
            .counts("camera-01", "month", None, None, None, None)
            .unwrap();
        assert_eq!(months.len(), 2);
        assert_eq!(months[0].0, "2026-12-01T00:00:00+08:00");

        let events = storage
            .events(Some("camera-01"), None, None, None, None, 10, 0)
            .unwrap();
        assert_eq!(events.len(), 3);
    }
}
