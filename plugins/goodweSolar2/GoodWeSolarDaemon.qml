import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Services
import qs.Modules.Plugins

PluginComponent {
    id: root

    property var popoutService: null

    readonly property bool autoManagePoller: pluginData?.autoManagePoller ?? true
    readonly property string configuredHost: {
        const h = (pluginData?.inverterHost || "").trim();
        return h.length > 0 ? h : "auto";
    }
    readonly property string customCachePath: (pluginData?.cacheFilePath || "").trim()

    readonly property string cacheFilePath: {
        if (root.customCachePath.length > 0) {
            return root.customCachePath;
        }
        const xdg = Quickshell.env("XDG_CACHE_HOME");
        const home = Quickshell.env("HOME") || "";
        const base = (xdg && xdg.length > 0) ? xdg : (home + "/.cache");
        return base + "/goodwe_solar.json";
    }

    readonly property string pollerScriptPath: {
        const resolved = Qt.resolvedUrl("./poller.py").toString();
        if (resolved.startsWith("file://")) {
            return decodeURIComponent(resolved.substring(7));
        }
        if (pluginService && typeof pluginService.getPluginPath === "function") {
            const p = pluginService.getPluginPath(pluginId) || "";
            if (p.length > 0) {
                return p.replace(/^file:\/\//, "") + "/poller.py";
            }
        }
        return resolved;
    }

    readonly property var pollerCommand: {
        const args = [
            "python3",
            root.pollerScriptPath,
            "--auto-venv",
            "--host",
            root.configuredHost
        ];
        if (root.customCachePath.length > 0) {
            args.push("--output", root.customCachePath);
        }
        return args;
    }

    function isExternalPollerFresh() {
        try {
            cacheProbeView.reload();
            const raw = cacheProbeView.text();
            if (!raw || !raw.trim()) return false;
            const parsed = JSON.parse(raw);
            const ts = parsed.timestamp || 0;
            const nowSec = Math.floor(Date.now() / 1000);
            return ts > 0 && (nowSec - ts) < 18;
        } catch (e) {
            return false;
        }
    }

    function ensurePollerRunning() {
        if (!root.autoManagePoller) {
            if (pollerProc.running) {
                pollerProc.running = false;
            }
            return;
        }
        if (pollerProc.running) {
            return;
        }
        if (root.isExternalPollerFresh()) {
            return;
        }
        if (root.pollerScriptPath.length > 0) {
            pollerProc.command = root.pollerCommand;
            pollerProc.running = true;
        }
    }

    function restartManagedPoller() {
        if (pollerProc.running) {
            restartTimer.restart();
            pollerProc.running = false;
        } else {
            ensurePollerRunning();
        }
    }

    FileView {
        id: cacheProbeView
        path: root.cacheFilePath
        blockLoading: false
    }

    Process {
        id: pollerProc
        command: root.pollerCommand
        running: false

        onExited: (exitCode) => {
            if (root.autoManagePoller && exitCode !== 0) {
                watchdogTimer.restart();
            }
        }
    }

    Timer {
        id: startupTimer
        interval: 2500
        repeat: false
        running: true
        onTriggered: root.ensurePollerRunning()
    }

    Timer {
        id: restartTimer
        interval: 800
        repeat: false
        running: false
        onTriggered: root.ensurePollerRunning()
    }

    Timer {
        id: watchdogTimer
        interval: 25000
        repeat: true
        running: root.autoManagePoller
        onTriggered: root.ensurePollerRunning()
    }

    onAutoManagePollerChanged: {
        if (!root.autoManagePoller && pollerProc.running) {
            pollerProc.running = false;
        } else if (root.autoManagePoller) {
            root.ensurePollerRunning();
        }
    }

    onConfiguredHostChanged: {
        if (pollerProc.running) {
            root.restartManagedPoller();
        }
    }

    onCustomCachePathChanged: {
        if (pollerProc.running) {
            root.restartManagedPoller();
        }
    }

    Component.onDestruction: {
        if (pollerProc.running) {
            pollerProc.running = false;
        }
    }
}
