//! The hook only posts edges. This state machine runs in the UI message loop.
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Action {
    Hold,
    Lock,
    Stop,
    Cancel,
    Wait(u32),
    None,
}

#[derive(Default)]
pub struct Gesture {
    down: Option<(usize, u64)>,
    tap: Option<(usize, u64)>,
    holding: bool,
    pub locked: bool,
}
impl Gesture {
    pub fn pending(&self) -> bool {
        self.down.is_some()
    }
    pub fn hit(&mut self, source: usize, pressed: bool, now: u64, mode: usize) -> Action {
        use Action::*;
        if pressed {
            if self.down.is_some() {
                return None;
            }
            self.down = Some((source, now));
            if self
                .tap
                .is_some_and(|(key, t)| key != source || now.saturating_sub(t) > 380)
            {
                self.tap = Option::None;
            }
            if self.locked || mode == 1 {
                return None;
            }
            return Wait(if self.tap.is_some() { 250 } else { 155 });
        }
        let Some((key, start)) = self.down else {
            return None;
        };
        if source != key {
            return None;
        }
        self.down = Option::None;
        if self.locked {
            *self = Self::default();
            return Stop;
        }
        let short = now.saturating_sub(start) < 250;
        if short && mode != 0 {
            if self.tap.take().is_some() && !self.holding {
                self.locked = true;
                return Lock;
            }
            self.tap = Some((source, now));
        } else {
            self.tap = Option::None;
        }
        if std::mem::take(&mut self.holding) {
            Stop
        } else {
            None
        }
    }
    pub fn timer(&mut self) -> Action {
        if self.down.is_some() && !self.locked && !self.holding {
            self.holding = true;
            self.tap = None;
            Action::Hold
        } else {
            Action::None
        }
    }
    pub fn interrupt(&mut self, escape: bool) -> Action {
        if self.locked && !escape {
            self.down = None;
            return Action::None;
        }
        let active = self.holding || self.locked;
        *self = Self::default();
        if active { Action::Cancel } else { Action::None }
    }
}
#[cfg(test)]
mod tests {
    use super::{Action::*, Gesture};
    #[test]
    fn cancels_shortcuts() {
        let mut g = Gesture::default();
        assert_eq!(g.hit(1, true, 1, 2), Wait(155));
        assert_eq!(g.interrupt(false), None);
        assert_eq!(g.timer(), None);
        g.hit(1, true, 500, 2);
        assert_eq!(g.timer(), Hold);
        assert_eq!(g.interrupt(false), Cancel);
        assert_eq!(g.hit(1, false, 800, 2), None);
    }
    #[test]
    fn hybrid_and_toggle() {
        for mode in [1, 2] {
            let mut g = Gesture::default();
            for t in [10, 220] {
                g.hit(1, true, t, mode);
                assert_eq!(
                    g.hit(1, false, t + 75, mode),
                    if t == 10 { None } else { Lock }
                );
            }
            assert_eq!(g.interrupt(false), None);
            assert_eq!(g.interrupt(true), Cancel);
        }
    }
    #[test]
    fn independent_sources() {
        let mut g = Gesture::default();
        g.hit(1, true, 1, 2);
        g.hit(1, false, 2, 2);
        g.hit(2, true, 20, 2);
        assert_eq!(g.hit(2, false, 50, 2), None);
        g.hit(1, true, 900, 0);
        assert_eq!(g.timer(), Hold);
        assert_eq!(g.hit(2, false, 990, 0), None);
        assert_eq!(g.hit(1, false, 1200, 0), Stop);
    }
}
