//! Watching what a Windows host's focused window does with the pointer.
//!
//! The Windows half of [`super::pointer_watch`], and simpler than the KDE
//! one: Windows answers the questions directly. Which window has focus, which
//! program owns it, whether it covers its monitor, and whether the cursor is
//! confined or hidden are all plain calls any program in the session can
//! make, so this asks four times a second rather than loading anything into
//! the desktop.
//!
//! Polling rather than an event hook because two of the four have no event:
//! nothing announces that the cursor was confined or hidden. A foreground
//! hook would catch focus changes sooner but still leave those to a timer.
//!
//! What the answers mean is decided in [`super::pointer_intent::intent_of_windows`],
//! where it can be tested off Windows.

#![cfg(windows)]

use std::sync::Arc;
use std::time::Duration;

use windows_sys::Win32::Foundation::{CloseHandle, HWND, RECT};
use windows_sys::Win32::Graphics::Gdi::{
    GetMonitorInfoW, MonitorFromWindow, MONITORINFO, MONITOR_DEFAULTTONEAREST,
};
use windows_sys::Win32::System::Threading::{
    OpenProcess, QueryFullProcessImageNameW, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    GetClipCursor, GetCursorInfo, GetForegroundWindow, GetSystemMetrics, GetWindowRect,
    GetWindowThreadProcessId, CURSORINFO, CURSOR_SHOWING, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN,
    SM_MOUSEPRESENT, SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN,
};

use crate::state::AppState;

use super::pointer_intent::{intent_of_windows, PointerIntent, WindowsSample};
use super::pointer_watch::Changes;

/// How often the focused window is looked at. Fast enough that a game taking
/// the pointer is followed before the first camera turn is missed by much,
/// slow enough to cost nothing measurable.
const INTERVAL: Duration = Duration::from_millis(250);

/// Start watching, and keep watching for as long as the process runs.
pub fn spawn(state: Arc<AppState>) {
    tauri::async_runtime::spawn(async move {
        eprintln!("dusk: watching the host's focused window");
        let mut changes = Changes::new();
        let mut tick = tokio::time::interval(INTERVAL);
        loop {
            tick.tick().await;
            let Some(sample) = sample() else { continue };
            // Read each time, as the KDE watcher does, so a program written
            // down mid-stream counts from the next look.
            let denied = state.store.lock().await.pointer_not_games.clone();
            let intent = intent_of_windows(&sample, &denied);
            if let Some(intent) = changes.next(intent) {
                // The program is named here and nowhere else; see the KDE
                // watcher for why the log is the place for it.
                eprintln!(
                    "dusk: the host's focused window {} the pointer ({})",
                    match intent {
                        PointerIntent::Locked => "has taken",
                        PointerIntent::Free => "has released",
                    },
                    sample.program
                );
                state.set_pointer(intent);
            }
        }
    });
}

/// What Windows says about the focused window and the cursor right now, or
/// `None` when nothing has focus (the lock screen, a desktop switch).
fn sample() -> Option<WindowsSample> {
    // SAFETY: plain user32/kernel32 queries on stack buffers that outlive
    // them; the one handle opened is closed before returning.
    unsafe {
        let window = GetForegroundWindow();
        if window.is_null() {
            return None;
        }
        let program = program_of(window).unwrap_or_default();

        let mut cursor: CURSORINFO = std::mem::zeroed();
        cursor.cbSize = std::mem::size_of::<CURSORINFO>() as u32;
        let cursor_hidden = GetCursorInfo(&mut cursor) != 0 && cursor.flags & CURSOR_SHOWING == 0;

        Some(WindowsSample {
            program,
            fullscreen: covers_its_monitor(window),
            clipped: cursor_confined(),
            cursor_hidden,
            mouse_present: GetSystemMetrics(SM_MOUSEPRESENT) != 0,
        })
    }
}

/// The program that owns a window, as its file name without `.exe`.
unsafe fn program_of(window: HWND) -> Option<String> {
    let mut pid = 0u32;
    GetWindowThreadProcessId(window, &mut pid);
    if pid == 0 {
        return None;
    }
    let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
    if process.is_null() {
        return None;
    }
    let mut buffer = [0u16; 1024];
    let mut len = buffer.len() as u32;
    let ok = QueryFullProcessImageNameW(process, PROCESS_NAME_WIN32, buffer.as_mut_ptr(), &mut len);
    CloseHandle(process);
    if ok == 0 {
        return None;
    }
    let path = String::from_utf16_lossy(&buffer[..len as usize]);
    std::path::Path::new(&path)
        .file_stem()
        .map(|stem| stem.to_string_lossy().into_owned())
}

/// Whether a window covers the whole of the monitor it is on.
unsafe fn covers_its_monitor(window: HWND) -> bool {
    let mut rect: RECT = std::mem::zeroed();
    if GetWindowRect(window, &mut rect) == 0 {
        return false;
    }
    let monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
    let mut info: MONITORINFO = std::mem::zeroed();
    info.cbSize = std::mem::size_of::<MONITORINFO>() as u32;
    if GetMonitorInfoW(monitor, &mut info) == 0 {
        return false;
    }
    let m = info.rcMonitor;
    rect.left <= m.left && rect.top <= m.top && rect.right >= m.right && rect.bottom >= m.bottom
}

/// Whether the cursor is confined to less than the whole desktop.
unsafe fn cursor_confined() -> bool {
    let mut clip: RECT = std::mem::zeroed();
    if GetClipCursor(&mut clip) == 0 {
        return false;
    }
    let left = GetSystemMetrics(SM_XVIRTUALSCREEN);
    let top = GetSystemMetrics(SM_YVIRTUALSCREEN);
    let right = left + GetSystemMetrics(SM_CXVIRTUALSCREEN);
    let bottom = top + GetSystemMetrics(SM_CYVIRTUALSCREEN);
    clip.left > left || clip.top > top || clip.right < right || clip.bottom < bottom
}
