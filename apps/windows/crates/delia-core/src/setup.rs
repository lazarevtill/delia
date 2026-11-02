//! The guided-setup step runner and the disk-space rule, as specified in docs/specs/setup.md (R1 to R10, R12).
//! The runner only decides; the app runs each step it is told to start and reports back with an event.

use std::collections::BTreeMap;

pub struct StepDef {
    pub id: String,
    pub needs_user: bool,
    pub depends_on: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum StepState {
    Pending,
    Running,
    WaitingForUser,
    Done,
    Failed(String),
    Skipped,
}

pub enum SetupEvent {
    Start,
    Finished(String),
    /// The step's id and the reason it failed.
    Failed(String, String),
    UserCompleted(String),
    UserSkipped(String),
    Retry(String),
    Rerun(String),
}

#[derive(Debug, PartialEq, Eq)]
pub enum SetupEffect {
    /// The app starts this automatic step.
    StartStep(String),
}

struct Step {
    id: String,
    needs_user: bool,
    deps: Vec<usize>,
    state: StepState,
}

pub struct SetupRunner {
    steps: Vec<Step>,
    max_parallel: usize,
    started: bool,
}

impl SetupRunner {
    /// Checks `max_parallel` and the step graph (R10) and restores the saved states (R7).
    pub fn new(
        steps: Vec<StepDef>,
        max_parallel: usize,
        saved: &BTreeMap<String, StepState>,
    ) -> Result<SetupRunner, String> {
        if max_parallel < 1 {
            return Err(format!(
                "maxParallel is {max_parallel}; it must be at least 1"
            ));
        }
        let index = |id: &str| steps.iter().position(|s| s.id == id);
        for (i, step) in steps.iter().enumerate() {
            if index(&step.id) != Some(i) {
                return Err(format!("duplicate step id {:?}", step.id));
            }
        }
        let mut resolved = Vec::with_capacity(steps.len());
        for step in &steps {
            let deps = step
                .depends_on
                .iter()
                .map(|d| {
                    index(d).ok_or_else(|| {
                        format!("step {:?} depends on unknown step {:?}", step.id, d)
                    })
                })
                .collect::<Result<Vec<_>, _>>()?;
            resolved.push(deps);
        }
        let mut marks = vec![Mark::New; steps.len()];
        for (i, step) in steps.iter().enumerate() {
            if has_cycle(i, &resolved, &mut marks) {
                return Err(format!(
                    "the dependencies of step {:?} form a cycle",
                    step.id
                ));
            }
        }
        let steps = steps
            .into_iter()
            .zip(resolved)
            .map(|(def, deps)| {
                let state = match saved.get(&def.id) {
                    Some(s @ (StepState::Done | StepState::Skipped)) => s.clone(),
                    _ => StepState::Pending,
                };
                Step {
                    id: def.id,
                    needs_user: def.needs_user,
                    deps,
                    state,
                }
            })
            .collect();
        let mut runner = SetupRunner {
            steps,
            max_parallel,
            started: false,
        };
        // A step defined after the user skipped one it depends on is skipped too.
        runner.skip_dependents_of_skipped();
        Ok(runner)
    }

    /// Applies one event and returns the steps the app must start (R1 to R6, R9).
    pub fn handle(&mut self, event: SetupEvent) -> Vec<SetupEffect> {
        use StepState::*;
        let id = match &event {
            SetupEvent::Start => {
                self.started = true;
                return self.schedule();
            }
            SetupEvent::Finished(id)
            | SetupEvent::Failed(id, _)
            | SetupEvent::UserCompleted(id)
            | SetupEvent::UserSkipped(id)
            | SetupEvent::Retry(id)
            | SetupEvent::Rerun(id) => id,
        };
        let Some(i) = self.steps.iter().position(|s| s.id == *id) else {
            return Vec::new();
        };
        let to = match (&event, &self.steps[i].state) {
            (SetupEvent::Finished(_), Running) => Done,
            (SetupEvent::Failed(_, reason), Running) => Failed(reason.clone()),
            (SetupEvent::UserCompleted(_), WaitingForUser) => Done,
            (SetupEvent::UserSkipped(_), WaitingForUser | Failed(_)) => Skipped,
            (SetupEvent::Retry(_), Failed(_)) => Pending,
            (SetupEvent::Rerun(_), Done | Skipped) => Pending,
            _ => return Vec::new(),
        };
        let mut roots = vec![i];
        if let SetupEvent::Rerun(_) = event {
            // A skipped dependency would keep the rerun step pending forever, so it runs again too.
            roots.extend(
                self.dependencies(i)
                    .into_iter()
                    .filter(|&d| self.steps[d].state == Skipped),
            );
        }
        let affected = match event {
            SetupEvent::UserSkipped(_) | SetupEvent::Rerun(_) => self.with_dependents(&roots),
            _ => roots,
        };
        if matches!(event, SetupEvent::Rerun(_))
            && affected.iter().any(|&j| self.steps[j].state == Running)
        {
            // R6: resetting a running step would start it a second time while it still runs.
            return Vec::new();
        }
        for j in affected {
            self.steps[j].state = to.clone();
        }
        if let SetupEvent::Rerun(_) = event {
            // Outside the reset steps every dependent of a skipped step is already skipped,
            // so this re-skips only a reset step that still waits on another skipped one.
            self.skip_dependents_of_skipped();
        }
        self.schedule()
    }

    /// Every step's id and state, in definition order.
    pub fn states(&self) -> Vec<(String, StepState)> {
        self.steps
            .iter()
            .map(|s| (s.id.clone(), s.state.clone()))
            .collect()
    }

    /// R8: every step is done or skipped.
    pub fn is_complete(&self) -> bool {
        self.steps
            .iter()
            .all(|s| matches!(s.state, StepState::Done | StepState::Skipped))
    }

    /// R1 to R3: in definition order, each pending step whose dependencies are all done shows its card,
    /// or starts while a slot is free.
    fn schedule(&mut self) -> Vec<SetupEffect> {
        let mut effects = Vec::new();
        if !self.started {
            return effects;
        }
        let mut running = self
            .steps
            .iter()
            .filter(|s| s.state == StepState::Running)
            .count();
        for i in 0..self.steps.len() {
            let ready = self.steps[i].state == StepState::Pending
                && self.steps[i]
                    .deps
                    .iter()
                    .all(|&d| self.steps[d].state == StepState::Done);
            if !ready {
                continue;
            }
            if self.steps[i].needs_user {
                self.steps[i].state = StepState::WaitingForUser;
            } else if running < self.max_parallel {
                self.steps[i].state = StepState::Running;
                running += 1;
                effects.push(SetupEffect::StartStep(self.steps[i].id.clone()));
            }
        }
        effects
    }

    /// R5 to R7: every step that depends, directly or not, on a skipped step becomes skipped,
    /// so a pending step never waits on a skipped one.
    fn skip_dependents_of_skipped(&mut self) {
        let skipped: Vec<usize> = (0..self.steps.len())
            .filter(|&i| self.steps[i].state == StepState::Skipped)
            .collect();
        for j in self.with_dependents(&skipped) {
            self.steps[j].state = StepState::Skipped;
        }
    }

    /// Every step the step at `i` depends on, directly or not.
    fn dependencies(&self, i: usize) -> Vec<usize> {
        let mut seen = vec![false; self.steps.len()];
        let mut stack = self.steps[i].deps.clone();
        while let Some(d) = stack.pop() {
            if !seen[d] {
                seen[d] = true;
                stack.extend(&self.steps[d].deps);
            }
        }
        (0..seen.len()).filter(|&d| seen[d]).collect()
    }

    /// The steps in `roots` and every step that depends on one of them, directly or not.
    fn with_dependents(&self, roots: &[usize]) -> Vec<usize> {
        let mut hit = vec![false; self.steps.len()];
        for &i in roots {
            hit[i] = true;
        }
        let mut changed = true;
        while changed {
            changed = false;
            for (j, step) in self.steps.iter().enumerate() {
                if !hit[j] && step.deps.iter().any(|&d| hit[d]) {
                    hit[j] = true;
                    changed = true;
                }
            }
        }
        (0..hit.len()).filter(|&j| hit[j]).collect()
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Mark {
    New,
    Visiting,
    Done,
}

/// Depth-first search: reaching a step that is still being visited closes a cycle.
fn has_cycle(i: usize, deps: &[Vec<usize>], marks: &mut [Mark]) -> bool {
    match marks[i] {
        Mark::Visiting => return true,
        Mark::Done => return false,
        Mark::New => {}
    }
    marks[i] = Mark::Visiting;
    if deps[i].iter().any(|&d| has_cycle(d, deps, marks)) {
        return true;
    }
    marks[i] = Mark::Done;
    false
}

/// R12: `disk-space` passes when the free bytes are at least the minimum.
pub fn enough_disk(free_bytes: u64, min_free_bytes: u64) -> bool {
    free_bytes >= min_free_bytes
}

#[cfg(test)]
mod tests {
    use super::enough_disk;

    // spec: setup R12
    #[test]
    fn enough_disk_needs_at_least_the_minimum() {
        assert!(enough_disk(5_000_000_000, 5_000_000_000));
        assert!(!enough_disk(4_999_999_999, 5_000_000_000));
        assert!(enough_disk(u64::MAX, 5_000_000_000));
    }
}
