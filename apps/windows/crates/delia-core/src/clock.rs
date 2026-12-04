// Spec: docs/specs/recording.md R39.
//! The recording clock counts suspend time, so resumed audio keeps its place in the call.
#[cfg(not(target_os = "linux"))]
pub use std::time::Instant;

#[cfg(target_os = "linux")]
pub use linux::Instant;

#[cfg(target_os = "linux")]
mod linux {
    use std::time::Duration;

    /// Linux's standard Instant uses CLOCK_MONOTONIC, which excludes suspend. BOOTTIME
    /// includes it without depending on the wall clock, time zone, or network time changes.
    #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
    pub struct Instant(Duration);

    impl Instant {
        pub fn now() -> Self {
            let mut time = libc::timespec {
                tv_sec: 0,
                tv_nsec: 0,
            };
            // SAFETY: a valid out pointer; CLOCK_BOOTTIME is present on every supported kernel.
            assert_eq!(
                unsafe { libc::clock_gettime(libc::CLOCK_BOOTTIME, &mut time) },
                0
            );
            Self(Duration::new(time.tv_sec as u64, time.tv_nsec as u32))
        }
        pub fn elapsed(self) -> Duration {
            Self::now().saturating_duration_since(self)
        }
        pub fn duration_since(self, earlier: Self) -> Duration {
            self.saturating_duration_since(earlier)
        }
        pub fn saturating_duration_since(self, earlier: Self) -> Duration {
            self.0.saturating_sub(earlier.0)
        }
        pub fn checked_duration_since(self, earlier: Self) -> Option<Duration> {
            self.0.checked_sub(earlier.0)
        }
        pub fn checked_add(self, duration: Duration) -> Option<Self> {
            self.0.checked_add(duration).map(Self)
        }
        pub fn checked_sub(self, duration: Duration) -> Option<Self> {
            self.0.checked_sub(duration).map(Self)
        }
    }
    impl std::ops::Add<Duration> for Instant {
        type Output = Self;
        fn add(self, rhs: Duration) -> Self {
            self.checked_add(rhs).expect("recording clock overflow")
        }
    }
    impl std::ops::Sub<Duration> for Instant {
        type Output = Self;
        fn sub(self, rhs: Duration) -> Self {
            self.checked_sub(rhs).expect("recording clock underflow")
        }
    }
    impl std::ops::Sub for Instant {
        type Output = Duration;
        fn sub(self, rhs: Self) -> Duration {
            self.duration_since(rhs)
        }
    }
    impl std::ops::AddAssign<Duration> for Instant {
        fn add_assign(&mut self, rhs: Duration) {
            *self = *self + rhs;
        }
    }
    impl std::ops::SubAssign<Duration> for Instant {
        fn sub_assign(&mut self, rhs: Duration) {
            *self = *self - rhs;
        }
    }
}
