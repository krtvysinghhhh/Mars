//! Durable scheduling stops at a local review task. A tick never holds a
//! provider credential, dispatches an agent or replays a claimed operation.
use super::{agent::AutomationInput, Store};
use rusqlite::{params, Error, Result, TransactionBehavior};
use serde_json::{json, Value};

pub struct Rule<'a> {
    pub kind: &'a str,
    pub zone: &'a str,
    pub missed: &'a str,
    pub retries: i64,
}

const LAST_DUE: i64 = 253_402_300_799;

pub(super) fn validate(input: &AutomationInput<'_>) -> Result<()> {
    if input.id.is_empty()
        || input.id.len() > 64
        || !input
            .id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
        || input.name.trim().is_empty()
        || input.name.len() > 128
        || input.name.chars().any(char::is_control)
        || input.prompt.trim().is_empty()
        || input.prompt.len() > 262144
        || !(60..=31_536_000).contains(&input.interval)
        || !(0..=LAST_DUE).contains(&input.next_due)
    {
        return Err(Error::InvalidQuery);
    }
    Ok(())
}

impl Store {
    pub fn automation_save(
        &mut self,
        input: &AutomationInput<'_>,
        rule: &Rule<'_>,
        edit: bool,
    ) -> Result<()> {
        validate(input)?;
        if !matches!(rule.kind, "once" | "interval" | "wake")
            || !matches!(rule.missed, "coalesce" | "skip")
            || !(0..=3).contains(&rule.retries)
            || rule.zone.is_empty()
            || rule.zone.len() > 64
            || !rule
                .zone
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"_+-/".contains(&b))
        {
            return Err(Error::InvalidQuery);
        }
        let tx = self
            .0
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        if edit {
            if tx.execute(
                "UPDATE automation SET name=?3,prompt=?4,interval_seconds=?5,next_due=?6,enabled=?7
                 WHERE project_id=?1 AND id=?2",
                params![
                    input.p,
                    input.id,
                    input.name,
                    input.prompt,
                    input.interval,
                    input.next_due,
                    input.enabled
                ],
            )? != 1
            {
                return Err(Error::QueryReturnedNoRows);
            }
        } else {
            insert(&tx, input)?;
        }
        tx.execute(
            "INSERT INTO automation_rule(schedule_id,kind,zone,missed,retries) VALUES(?1,?2,?3,?4,?5)
             ON CONFLICT(schedule_id) DO UPDATE SET kind=excluded.kind,zone=excluded.zone,
             missed=excluded.missed,retries=excluded.retries",
            params![input.id,rule.kind,rule.zone,rule.missed,rule.retries],
        )?;
        tx.commit()
    }

    /// Non-interactive wake events and timed checks are separate. A missed
    /// wake is never fabricated from elapsed wall time.
    pub fn automation_tick(&mut self, p: &str, now: i64, wake: bool) -> Result<Value> {
        if !(0..=LAST_DUE).contains(&now) {
            return Err(Error::InvalidQuery);
        }
        let tx = self
            .0
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let recovered = tx.execute(
            "UPDATE task SET state='failed',outcome='Review lease expired. Check effects before retry.'
             WHERE project_id=?1 AND state='running' AND lease_until<=?2
             AND id IN (SELECT task_id FROM automation_run WHERE project_id=?1)",
            params![p,now],
        )?;
        // Keep at most one outstanding review per schedule. Deferred intervals
        // are coalesced when the review is resolved. Never fetch all prompts.
        let due = {
            let mut statement = tx.prepare(
                "SELECT a.id,a.interval_seconds,a.next_due,coalesce(r.kind,'interval'),coalesce(r.missed,'coalesce')
                 FROM automation a LEFT JOIN automation_rule r ON r.schedule_id=a.id
                 WHERE a.project_id=?1 AND a.enabled=1 AND a.next_due<=?2
                   AND (coalesce(r.kind,'interval')='wake')=?3
                   AND NOT EXISTS (
                     SELECT 1 FROM automation_run h JOIN task t ON t.id=h.task_id
                     WHERE h.project_id=a.project_id AND h.schedule_id=a.id AND t.state IN ('waiting','running'))
                 ORDER BY a.next_due,a.id LIMIT 20",
            )?;
            let rows = statement.query_map(params![p, now, wake], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, i64>(1)?,
                    r.get::<_, i64>(2)?,
                    r.get::<_, String>(3)?,
                    r.get::<_, String>(4)?,
                ))
            })?;
            rows.collect::<Result<Vec<_>>>()?
        };
        let (mut queued, mut skipped) = (0, 0);
        for (id, interval, first, kind, missed) in due {
            if interval < 60 || first < 0 {
                return Err(Error::InvalidQuery);
            }
            // Elapsed-time intervals remain aligned even after sleep. Display
            // zone is metadata only. Timestamps are UTC seconds throughout.
            let (due, next) = match kind.as_str() {
                "once" => (first, None),
                "wake" => (now, Some(now + 60)),
                "interval" => {
                    let recent = now - (now - first) % interval;
                    (
                        recent,
                        recent.checked_add(interval).filter(|v| *v <= LAST_DUE),
                    )
                }
                _ => return Err(Error::InvalidQuery),
            };
            let exists: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM automation_run WHERE project_id=?1 AND schedule_id=?2 AND due=?3)",
                params![p,id,due], |row| row.get(0),
            )?;
            if !exists {
                let task = if missed == "skip" && now - due >= 60 {
                    skipped += 1;
                    None
                } else {
                    let task: i64 = tx.query_row(
                        "INSERT INTO task(project_id,description,due)
                         SELECT project_id,prompt,?3 FROM automation WHERE project_id=?1 AND id=?2 RETURNING id",
                        params![p,id,now], |row| row.get(0),
                    )?;
                    queued += 1;
                    Some(task)
                };
                tx.execute(
                    "INSERT INTO automation_run(project_id,schedule_id,name,due,queued_at,attempt,task_id)
                     SELECT project_id,id,name,?3,?4,0,?5 FROM automation WHERE project_id=?1 AND id=?2",
                    params![p,id,due,now,task],
                )?;
            }
            tx.execute(
                "UPDATE automation SET next_due=coalesce(?3,next_due),enabled=(?3 IS NOT NULL) WHERE project_id=?1 AND id=?2",
                params![p,id,next],
            )?;
        }
        tx.commit()?;
        Ok(json!({"queued":queued,"skipped":skipped,"recovered":recovered}))
    }

    /// A fresh human decision is required after a failure. The exact previous
    /// prompt is used even when someone edited the schedule in another window.
    pub fn automation_retry(&mut self, p: &str, previous: i64, now: i64) -> Result<i64> {
        let tx = self
            .0
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let task: i64 = tx.query_row(
            "INSERT INTO task(project_id,description,due)
             SELECT t.project_id,t.description,?3 FROM task t JOIN automation_run h ON h.task_id=t.id
             JOIN automation a ON a.id=h.schedule_id AND a.project_id=h.project_id
             JOIN automation_rule r ON r.schedule_id=a.id
             WHERE t.project_id=?1 AND t.id=?2 AND t.state='failed' AND h.attempt<r.retries
               AND (a.enabled=1 OR r.kind='once')
               AND NOT EXISTS (SELECT 1 FROM automation_run x
                 WHERE x.project_id=?1 AND x.schedule_id=a.id AND x.entry>h.entry)
             RETURNING id",
            params![p,previous,now], |r|r.get(0),
        )?;
        tx.execute(
            "INSERT INTO automation_run(project_id,schedule_id,name,due,queued_at,attempt,task_id)
             SELECT project_id,schedule_id,name,due,?3,attempt+1,?4 FROM automation_run WHERE project_id=?1 AND task_id=?2",
            params![p,previous,now,task],
        )?;
        tx.commit()?;
        Ok(task)
    }

    pub fn automation_prompt(&self, p: &str, id: &str) -> Result<String> {
        self.0.query_row(
            "SELECT prompt FROM automation WHERE project_id=?1 AND id=?2",
            params![p, id],
            |r| r.get(0),
        )
    }

    pub fn automation_review(&self, p: &str, task: i64, now: i64) -> Result<String> {
        self.0.query_row(
            "UPDATE task SET state='running', lease_until=?3+300
             WHERE project_id=?1 AND id=?2 AND state='waiting' AND due<=?3
             AND EXISTS(SELECT 1 FROM automation_run WHERE project_id=?1 AND task_id=?2)
             RETURNING description",
            params![p, task, now],
            |r| r.get(0),
        )
    }

    /// Bounded dashboard. No prompt contents or outcome text are returned.
    pub fn automation_dashboard(&self, p: &str) -> Result<Value> {
        let tx = self.0.unchecked_transaction()?;
        let mut statement = tx.prepare(
            "SELECT a.id,a.name,a.interval_seconds,a.next_due,a.enabled,
                    coalesce(r.kind,'interval'),coalesce(r.zone,'UTC'),coalesce(r.missed,'coalesce'),coalesce(r.retries,0)
             FROM automation a LEFT JOIN automation_rule r ON r.schedule_id=a.id
             WHERE a.project_id=?1 ORDER BY a.enabled DESC,a.next_due,a.id LIMIT 200",
        )?;
        let schedules = statement.query_map([p], |r| Ok(json!({
            "id":r.get::<_,String>(0)?, "name":r.get::<_,String>(1)?, "interval":r.get::<_,i64>(2)?,
            "due":r.get::<_,i64>(3)?, "enabled":r.get::<_,bool>(4)?, "kind":r.get::<_,String>(5)?,
            "zone":r.get::<_,String>(6)?, "missed":r.get::<_,String>(7)?, "retries":r.get::<_,i64>(8)?
        })))?.collect::<Result<Vec<_>>>()?;
        let mut history = tx.prepare(
            "SELECT h.entry,h.name,h.due,h.queued_at,h.attempt,h.task_id,coalesce(t.state,'skipped'),
                coalesce(t.state='failed' AND h.attempt<r.retries AND (a.enabled=1 OR r.kind='once')
                AND NOT EXISTS (SELECT 1 FROM automation_run x
                  WHERE x.project_id=?1 AND x.schedule_id=h.schedule_id AND x.entry>h.entry),0)
             FROM automation_run h LEFT JOIN task t ON h.task_id=t.id
             LEFT JOIN automation a ON a.id=h.schedule_id AND a.project_id=h.project_id
             LEFT JOIN automation_rule r ON r.schedule_id=a.id
             WHERE h.project_id=?1 ORDER BY h.entry DESC LIMIT 50",
        )?;
        let runs = history.query_map([p], |r| Ok(json!({
            "id":r.get::<_,i64>(0)?, "name":r.get::<_,String>(1)?, "due":r.get::<_,i64>(2)?,
            "at":r.get::<_,i64>(3)?, "attempt":r.get::<_,i64>(4)?, "task":r.get::<_,Option<i64>>(5)?,
            "state":r.get::<_,String>(6)?, "retry":r.get::<_,bool>(7)?
        })))?.collect::<Result<Vec<_>>>()?;
        Ok(json!({"schedules":schedules,"runs":runs}))
    }
}

pub(super) fn insert(db: &rusqlite::Connection, input: &AutomationInput<'_>) -> Result<()> {
    validate(input)?;
    db.execute(
        "INSERT INTO project VALUES(?1,?1) ON CONFLICT DO NOTHING",
        [input.p],
    )?;
    if db.execute(
        "INSERT INTO automation(id,project_id,name,prompt,interval_seconds,next_due,enabled)
         SELECT ?1,?2,?3,?4,?5,?6,?7
         WHERE NOT EXISTS(SELECT 1 FROM automation_run WHERE project_id=?2 AND schedule_id=?1)",
        params![
            input.id,
            input.p,
            input.name,
            input.prompt,
            input.interval,
            input.next_due,
            input.enabled
        ],
    )? != 1
    {
        return Err(Error::InvalidQuery);
    }
    Ok(())
}

#[test]
fn interval_review_deduplicates_occurrences_across_boundary() -> Result<()> {
    let mut db = Store::open(":memory:")?;
    db.automation_save(
        &AutomationInput {
            p: "p",
            id: "repeat",
            name: "Review",
            prompt: "original",
            interval: 300,
            next_due: 0,
            enabled: true,
        },
        &Rule {
            kind: "interval",
            zone: "UTC",
            missed: "coalesce",
            retries: 1,
        },
        false,
    )?;
    assert_eq!(db.automation_tick("p", 599, false)?["queued"], 1);
    let dashboard = db.automation_dashboard("p")?;
    assert_eq!(dashboard["runs"][0]["due"], 300);
    assert_eq!(dashboard["schedules"][0]["due"], 600);
    let task = dashboard["runs"][0]["task"].as_i64().unwrap();

    // Rewinding the schedule cannot duplicate an outstanding review.
    // Once resolved, an old occurrence remains deduplicated.
    assert!(db.automation_set("p", "repeat", None, Some(0))?);
    assert_eq!(db.automation_tick("p", 599, false)?["queued"], 0);
    assert!(db.finish("p", task, "cancelled", "cancelled")?);
    assert_eq!(db.automation_tick("p", 599, false)?["queued"], 0);
    // The boundary itself permits exactly one new occurrence.
    assert_eq!(db.automation_tick("p", 600, false)?["queued"], 1);
    assert_eq!(db.automation_tick("p", 600, false)?["queued"], 0);
    let dashboard = db.automation_dashboard("p")?;
    assert_eq!(dashboard["runs"].as_array().unwrap().len(), 2);
    assert_eq!(dashboard["runs"][0]["due"], 600);
    assert_eq!(dashboard["runs"][1]["due"], 300);
    assert_eq!(dashboard["schedules"][0]["due"], 900);
    let task = dashboard["runs"][0]["task"].as_i64().unwrap();
    assert!(db.automation_set("p", "repeat", None, Some(0))?);
    assert_eq!(db.automation_tick("p", 900, false)?["queued"], 0);
    assert!(db.finish("p", task, "cancelled", "cancelled")?);
    assert_eq!(db.automation_tick("p", 900, false)?["queued"], 1);
    assert_eq!(db.automation_tick("p", 900, false)?["queued"], 0);
    let dashboard = db.automation_dashboard("p")?;
    assert_eq!(dashboard["runs"].as_array().unwrap().len(), 3);
    assert_eq!(dashboard["runs"][0]["due"], 900);
    assert_eq!(dashboard["runs"][1]["due"], 600);
    assert_eq!(dashboard["runs"][2]["due"], 300);
    Ok(())
}

#[test]
fn expired_review_requires_a_single_explicit_retry() -> Result<()> {
    let mut db = Store::open(":memory:")?;
    let input = AutomationInput {
        p: "p",
        id: "a",
        name: "Review",
        prompt: "original",
        interval: 60,
        next_due: 100,
        enabled: true,
    };
    db.automation_save(
        &input,
        &Rule {
            kind: "once",
            zone: "UTC",
            missed: "skip",
            retries: 1,
        },
        false,
    )?;
    assert_eq!(db.automation_tick("p", 100, false)?["queued"], 1);
    let id = db.automation_dashboard("p")?["runs"][0]["task"]
        .as_i64()
        .unwrap();
    assert_eq!(db.automation_review("p", id, 100)?, "original");
    assert_eq!(db.automation_tick("p", 399, false)?["recovered"], 0);
    assert!(db.automation_retry("p", id, 399).is_err());
    assert_eq!(db.automation_tick("p", 400, false)?["recovered"], 1);
    let retry = db.automation_retry("p", id, 401)?;
    assert!(db.automation_retry("p", id, 401).is_err());
    assert_eq!(db.automation_review("p", retry, 402)?, "original");
    assert_eq!(db.automation_tick("p", 702, false)?["recovered"], 1);
    assert!(db.automation_retry("p", retry, 703).is_err());
    Ok(())
}
