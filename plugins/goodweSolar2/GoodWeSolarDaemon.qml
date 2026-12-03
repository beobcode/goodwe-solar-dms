import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Services
import qs.Modules.Plugins

PluginComponent {
    id: root

    property var popoutService: null
    property int lastExternalTimestamp: 0
    property bool missingDependency: false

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
            "--host",
            root.configuredHost
        ];
        if (root.customCachePath.length > 0) {
            args.push("--output", root.customCachePath);
        }
        return args;
    }

    function updateExternalTimestamp() {
        try {
            const raw = cacheProbeView.text();
            if (!raw || !raw.trim()) return;
            const parsed = JSON.parse(raw);
            root.lastExternalTimestamp = parsed.timestamp || 0;
        } catch (e) {
        }
    }

    function isExternalPollerFresh() {
        const nowSec = Math.floor(Date.now() / 1000);
        return root.lastExternalTimestamp > 0 && (nowSec - root.lastExternalTimestamp) < 20;
    }

    function ensurePollerRunning() {
        if (!root.autoManagePoller || root.missingDependency) {
            if (pollerProc.running) {
                pollerProc.running = false;
            }
            return;
        }
        if (pollerProc.running || root.isExternalPollerFresh()) {
            return;
        }
        if (root.pollerScriptPath.length > 0) {
            pollerProc.command = root.pollerCommand;
            pollerProc.running = true;
        }
    }

    function restartManagedPoller() {
        root.missingDependency = false;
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
        watchChanges: true
        onLoaded: root.updateExternalTimestamp()
        onFileChanged: cacheProbeView.reload()
    }

    Process {
        id: pollerProc
        command: root.pollerCommand
        running: false

        onExited: (exitCode) => {
            if (exitCode === 2) {
                root.missingDependency = true;
                ToastService?.showInfo("GoodWe Solar", "Install python-goodwe to enable local inverter polling.");
                return;
            }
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
        interval: 60000
        repeat: true
        running: root.autoManagePoller && !root.missingDependency
        onTriggered: root.ensurePollerRunning()
    }

    onAutoManagePollerChanged: {
        root.missingDependency = false;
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
