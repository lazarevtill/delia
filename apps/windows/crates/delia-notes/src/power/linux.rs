// Spec: docs/specs/recording.md R38.
use super::Power;
use delia_core::log::log;
use zbus::{Connection, OwnedFd, OwnedObjectPath, Proxy, Variant};

pub struct SystemRequired {
    reason: String,
}
impl SystemRequired {
    pub fn new(reason: &str) -> Self {
        Self {
            reason: reason.to_owned(),
        }
    }
}

impl Power for SystemRequired {
    fn keep_awake(&self) -> Box<dyn Send> {
        let request = zbus::block_on(async {
            if std::env::var_os("FLATPAK_ID").is_some() {
                portal(&self.reason).await
            } else {
                match logind(&self.reason).await {
                    Ok(request) => Ok(request),
                    Err(_) => portal(&self.reason).await,
                }
            }
        });
        request.unwrap_or_else(|_| {
            // As on Windows, failed inhibition must not prevent a recording or expose D-Bus details.
            log("could not set the power request", &[]);
            Box::new(())
        })
    }
}

async fn logind(reason: &str) -> zbus::Result<Box<dyn Send>> {
    let connection = Connection::system().await?;
    let proxy = Proxy::new(
        &connection,
        "org.freedesktop.login1",
        "/org/freedesktop/login1",
        "org.freedesktop.login1.Manager",
    )
    .await?;
    let app: serde_json::Value = serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/config/app.json"
    )))
    .expect("checked app configuration");
    let fd: OwnedFd = proxy
        .call(
            "Inhibit",
            &(
                "sleep:idle",
                app["displayName"].as_str().expect("displayName"),
                reason,
                "block",
            ),
        )
        .await?;
    Ok(Box::new(fd))
}

struct Portal {
    connection: Connection,
    path: OwnedObjectPath,
}
impl Drop for Portal {
    fn drop(&mut self) {
        zbus::block_on(async {
            if let Ok(proxy) = Proxy::new(
                &self.connection,
                "org.freedesktop.portal.Desktop",
                self.path.as_str(),
                "org.freedesktop.portal.Request",
            )
            .await
            {
                let _: zbus::Result<()> = proxy.call("Close", &()).await;
            }
        });
    }
}

async fn portal(reason: &str) -> zbus::Result<Box<dyn Send>> {
    let connection = Connection::session().await?;
    let proxy = Proxy::new(
        &connection,
        "org.freedesktop.portal.Desktop",
        "/org/freedesktop/portal/desktop",
        "org.freedesktop.portal.Inhibit",
    )
    .await?;
    let options = std::collections::HashMap::from([("reason", Variant::from(reason))]);
    // Suspend only: allow the display to blank while the call records.
    let path: OwnedObjectPath = proxy.call("Inhibit", &("", 4u32, options)).await?;
    drop(proxy);
    Ok(Box::new(Portal { connection, path }))
}

pub(crate) fn run_at_low_priority() {
    let config: serde_json::Value = serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/config/linux.json"
    )))
    .expect("checked Linux configuration");
    let wanted = config["workerNice"].as_i64().expect("workerNice") as i32;
    // Linux applies priority to the calling thread; new decoder workers inherit it.
    // SAFETY: zero selects the calling thread. Never raise an already-lower priority.
    let ok = unsafe {
        let current = libc::getpriority(libc::PRIO_PROCESS, 0);
        libc::setpriority(libc::PRIO_PROCESS, 0, current.max(wanted)) == 0
    };
    if !ok {
        log("could not lower the runner's priority", &[]);
    }
}

#[cfg(test)]
mod tests {
    // spec: recording R38
    #[test]
    fn only_the_worker_and_its_children_inherit_the_lower_priority() {
        // SAFETY: query of the calling thread.
        let before = unsafe { libc::getpriority(libc::PRIO_PROCESS, 0) };
        let (worker, child) = std::thread::spawn(|| {
            super::run_at_low_priority();
            // SAFETY: query of the calling thread.
            let worker = unsafe { libc::getpriority(libc::PRIO_PROCESS, 0) };
            let child = std::thread::spawn(|| unsafe { libc::getpriority(libc::PRIO_PROCESS, 0) })
                .join()
                .unwrap();
            (worker, child)
        })
        .join()
        .unwrap();
        assert!(worker >= before);
        assert_eq!(worker, child);
        assert_eq!(unsafe { libc::getpriority(libc::PRIO_PROCESS, 0) }, before);
    }
}
