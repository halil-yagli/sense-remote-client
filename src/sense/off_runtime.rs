//! Sense Remote (Sürüm 17, panic 2026-12-12): run a function that starts its own tokio runtime
//! (`#[tokio::main]`, `block_on`) from any thread.
//!
//! Such a function panics with "Cannot start a runtime from within a runtime" when the calling
//! thread already drives one (an async IPC handler, for example). There it runs on a short-lived
//! thread of its own and the caller waits for it; elsewhere it runs right here, as before.

use hbb_common::tokio;

/// Runs `f` on this thread, or on a new thread (joined) when this one is inside a tokio runtime.
/// `Err` only if `f` panicked on that new thread.
pub fn run<T, F>(f: F) -> std::thread::Result<T>
where
    T: Send + 'static,
    F: FnOnce() -> T + Send + 'static,
{
    if tokio::runtime::Handle::try_current().is_err() {
        return Ok(f());
    }
    std::thread::Builder::new()
        .name("sense-off-runtime".to_owned())
        .spawn(f)
        .map_err(|e| Box::new(e.to_string()) as Box<dyn std::any::Any + Send>)?
        .join()
}

#[cfg(test)]
mod tests {
    use super::run;
    use hbb_common::tokio;

    // Same shape as `privacy_mode::set_privacy_mode_state`: a function with its own runtime.
    #[tokio::main(flavor = "current_thread")]
    async fn own_runtime(v: i32) -> i32 {
        v + 1
    }

    #[test]
    fn plain_thread_runs_in_place() {
        let here = std::thread::current().id();
        let (v, ran_on) = run(move || (own_runtime(1), std::thread::current().id())).unwrap();
        assert_eq!(v, 2);
        assert_eq!(ran_on, here);
    }

    // The 2026-12-12 panic: called straight from an async context it panics; through `run` not.
    #[tokio::test]
    async fn inside_a_runtime_direct_call_panics() {
        assert!(std::panic::catch_unwind(|| own_runtime(1)).is_err());
    }

    #[tokio::test]
    async fn inside_a_runtime_runs_on_its_own_thread() {
        let here = std::thread::current().id();
        let (v, ran_on) = run(move || (own_runtime(41), std::thread::current().id())).unwrap();
        assert_eq!(v, 42);
        assert_ne!(ran_on, here);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn inside_a_multi_thread_runtime_too() {
        assert_eq!(run(|| own_runtime(9)).unwrap(), 10);
    }

    #[tokio::test]
    async fn a_panic_on_the_new_thread_is_an_err() {
        assert!(run(|| -> i32 { panic!("boom") }).is_err());
    }
}
