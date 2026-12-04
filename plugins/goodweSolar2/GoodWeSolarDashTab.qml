import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets
import qs.Modules.Plugins
import qs.Modules.DDash
import qs.Modules.DDash.Overview

DashTabComponent {
    id: root

    // Live Telemetry State
    property bool isOnline: false
    property string lastUpdated: ""
    property string inverterModel: "GoodWe Hybrid"
    property string inverterSerial: ""
    property string inverterIp: ""
    property string inverterFirmware: ""
    property string workMode: "Normal"

    property int pvPowerW: 0
    property int pv1PowerW: 0
    property int pv2PowerW: 0
    property int batteryPowerW: 0
    property int batteryChargeW: 0
    property int batteryDischargeW: 0
    property int batterySoc: 0
    property int batterySoh: 100
    property string batteryMode: "Idle"
    property real batteryVoltage: 0.0
    property real batteryCurrent: 0.0
    property real batteryTemp: 0.0

    property int houseConsumptionW: 0
    property int backupPowerW: 0
    property int gridPowerW: 0
    property int gridExportW: 0
    property int gridImportW: 0
    property real gridVoltage: 0.0
    property real gridFrequency: 50.0
    property string gridMode: "Connected"

    property real tempAir: 0.0
    property real tempInverter: 0.0

    property real eDayPvKwh: 0.0
    property real eTotalPvKwh: 0.0
    property real eDayExpKwh: 0.0
    property real eDayImpKwh: 0.0
    property real eDayLoadKwh: 0.0
    property real eDayChargeKwh: 0.0
    property real eDayDischargeKwh: 0.0

    property bool hasFault: false
    property bool hasWarning: false
    property string faultSummary: "System Normal"
    property var faultMessages: []

    // Historical Series
    property var historyPv: []
    property var historyLoad: []
    property var historyGrid: []
    property var historySoc: []
    property var historyBattery: []
    property var recentDays: []

    property string semsPortalUrl: pluginData.portalUrl || "https://au-semsplus.goodwe.com/"
    property int lastTelemetryTimestamp: 0

    // Enable native DankDash Edit, Add Widget, Drag, Resize, Reset & Clear All
    widgetGrid: grid
    focusTarget: grid.focusTarget
    implicitHeight: grid.implicitHeight

    menuActions: [
        {
            label: "Refresh Telemetry",
            iconName: "refresh",
            action: () => root.refreshTelemetry(true)
        },
        {
            label: "Open SEMS Portal",
            iconName: "open_in_new",
            action: () => Qt.openUrlExternally(root.semsPortalUrl)
        },
        {
            label: "Plugin Settings",
            iconName: "settings",
            action: () => {
                popoutService?.closeDankDash();
                if (typeof popoutService?.openSettingsWithTab === "function") {
                    popoutService.openSettingsWithTab("plugins");
                } else {
                    popoutService?.openSettings();
                }
            }
        }
    ]

    readonly property string cacheFilePath: {
        if (pluginData.cacheFilePath && pluginData.cacheFilePath.trim().length > 0) {
            return pluginData.cacheFilePath.trim();
        }
        const xdg = Quickshell.env("XDG_CACHE_HOME");
        const home = Quickshell.env("HOME") || "";
        const base = (xdg && xdg.length > 0) ? xdg : (home + "/.cache");
        return base + "/goodwe_solar.json";
    }

    readonly property string historyFilePath: {
        if (pluginData.cacheFilePath && pluginData.cacheFilePath.trim().length > 0) {
            const custom = pluginData.cacheFilePath.trim();
            const lastSlash = custom.lastIndexOf("/");
            const dir = lastSlash >= 0 ? custom.substring(0, lastSlash) : "";
            return (dir ? dir + "/" : "") + "goodwe_solar_history.json";
        }
        const xdg = Quickshell.env("XDG_CACHE_HOME");
        const home = Quickshell.env("HOME") || "";
        const base = (xdg && xdg.length > 0) ? xdg : (home + "/.cache");
        return base + "/goodwe_solar_history.json";
    }

    function formatWatts(w) {
        const absW = Math.abs(w);
        if (absW >= 1000) {
            return (absW / 1000).toFixed(2) + " kW";
        }
        return absW + " W";
    }

    function getBatteryIcon(soc, isCharging) {
        if (isCharging) return "battery_charging_full";
        if (soc >= 90) return "battery_full";
        if (soc >= 80) return "battery_6_bar";
        if (soc >= 60) return "battery_5_bar";
        if (soc >= 50) return "battery_4_bar";
        if (soc >= 30) return "battery_3_bar";
        if (soc >= 20) return "battery_2_bar";
        return "battery_alert";
    }

    function refreshTelemetry(notify) {
        cacheFileView.reload();
        historyFileView.reload();
        root.checkStaleness();
        if (notify) {
            ToastService?.showInfo("GoodWe Solar", "Refreshing telemetry...");
        }
    }

    function handleKeyEvent(event) {
        if (grid.handleKeyEvent(event))
            return true;
        if (root.editMode)
            return false;
        if (event.key === Qt.Key_R) {
            root.refreshTelemetry(true);
            return true;
        }
        return false;
    }

    function parseTelemetry() {
        try {
            const str = cacheFileView.text();
            if (!str || !str.trim()) {
                root.isOnline = false;
                return;
            }
            const data = JSON.parse(str);
            const nowSec = Math.floor(Date.now() / 1000);
            const ts = data.timestamp || 0;
            root.lastTelemetryTimestamp = ts;
            root.isOnline = (data.online ?? true) && ((nowSec - ts) < 30);
            root.lastUpdated = data.last_updated ?? "";
            root.inverterModel = data.model && data.model.length > 0 && data.model !== "Unknown" && !data.model.startsWith("\u4757") ? data.model : "GoodWe Hybrid";
            root.inverterSerial = data.serial ?? "";
            root.inverterIp = data.inverter_ip ?? "";
            root.inverterFirmware = data.firmware ?? "";
            root.workMode = data.work_mode ?? "Normal";

            root.pvPowerW = data.pv_power_w ?? 0;
            root.pv1PowerW = data.pv1_power_w ?? 0;
            root.pv2PowerW = data.pv2_power_w ?? 0;
            root.batteryPowerW = data.battery_power_w ?? 0;
            root.batteryChargeW = data.battery_charge_w ?? 0;
            root.batteryDischargeW = data.battery_discharge_w ?? 0;
            root.batterySoc = data.battery_soc ?? 0;
            root.batterySoh = data.battery_soh ?? 100;
            root.batteryMode = data.battery_mode ?? "Idle";
            root.batteryVoltage = data.battery_voltage ?? 0.0;
            root.batteryCurrent = data.battery_current ?? 0.0;
            root.batteryTemp = data.battery_temp ?? 0.0;

            root.houseConsumptionW = data.house_consumption_w ?? 0;
            root.backupPowerW = data.backup_power_w ?? 0;
            root.gridPowerW = data.grid_power_w ?? 0;
            root.gridExportW = data.grid_export_w ?? 0;
            root.gridImportW = data.grid_import_w ?? 0;
            root.gridVoltage = data.grid_voltage ?? 0.0;
            root.gridFrequency = data.grid_frequency ?? 50.0;
            root.gridMode = data.grid_mode ?? "Connected";

            root.tempAir = data.temp_air ?? 0.0;
            root.tempInverter = data.temp_inverter ?? 0.0;

            root.eDayPvKwh = data.e_day_pv_kwh ?? 0.0;
            root.eTotalPvKwh = data.e_total_pv_kwh ?? 0.0;
            root.eDayExpKwh = data.e_day_exp_kwh ?? 0.0;
            root.eDayImpKwh = data.e_day_imp_kwh ?? 0.0;
            root.eDayLoadKwh = data.e_day_load_kwh ?? 0.0;
            root.eDayChargeKwh = data.e_day_charge_kwh ?? 0.0;
            root.eDayDischargeKwh = data.e_day_discharge_kwh ?? 0.0;

            root.hasFault = data.has_fault ?? false;
            root.hasWarning = data.has_warning ?? false;
            root.faultSummary = data.fault_summary ?? "System Normal";
            root.faultMessages = data.fault_messages ?? [];

            if (data.history_pv) root.historyPv = data.history_pv;
            if (data.history_load) root.historyLoad = data.history_load;
            if (data.history_grid) root.historyGrid = data.history_grid;
            if (data.history_soc) root.historySoc = data.history_soc;
            if (data.history_battery) root.historyBattery = data.history_battery;
            if (data.recent_days) root.recentDays = data.recent_days;
        } catch (e) {
            root.isOnline = false;
        }
    }

    function parseHistory() {
        try {
            const str = historyFileView.text();
            if (!str || !str.trim()) return;
            const hData = JSON.parse(str);
            if (hData.history_pv) root.historyPv = hData.history_pv;
            if (hData.history_load) root.historyLoad = hData.history_load;
            if (hData.history_grid) root.historyGrid = hData.history_grid;
            if (hData.history_soc) root.historySoc = hData.history_soc;
            if (hData.history_battery) root.historyBattery = hData.history_battery;
            if (hData.recent_days) root.recentDays = hData.recent_days;
        } catch (e) {
        }
    }

    function checkStaleness() {
        if (!root.isOnline && root.lastTelemetryTimestamp === 0) return;
        const nowSec = Math.floor(Date.now() / 1000);
        if (root.lastTelemetryTimestamp > 0 && (nowSec - root.lastTelemetryTimestamp) >= 30) {
            root.isOnline = false;
        }
    }

    onLiveChanged: {
        if (live) {
            root.refreshTelemetry(false);
        }
    }

    Timer {
        id: stalenessTimer
        interval: 15000
        repeat: true
        running: root.live
        onTriggered: root.checkStaleness()
    }

    FileView {
        id: cacheFileView
        path: root.cacheFilePath
        watchChanges: root.live
        onLoaded: root.parseTelemetry()
        onFileChanged: if (root.live) cacheFileView.reload()
    }

    FileView {
        id: historyFileView
        path: root.historyFilePath
        watchChanges: root.live
        onLoaded: root.parseHistory()
        onFileChanged: if (root.live) historyFileView.reload()
    }

    // =========================================================================
    // Modular Customizable Widget Grid (Edit, Drag, Resize, Add/Remove, Tune)
    // =========================================================================
    DashWidgetGrid {
        id: grid
        width: parent.width
        entryId: root.entryId
        live: root.live
        editMode: root.editMode
        definitions: [
            {
                id: "hero",
                text: "System Status",
                icon: "solar_power",
                component: heroWidget,
                w: 4,
                h: 1,
                minW: 2,
                minH: 1,
                maxW: 4,
                maxH: 2,
                options: [
                    DashRegistry.toneOption(),
                    DashRegistry.toggle("showIp", "Show Inverter IP", true),
                    DashRegistry.toggle("showPortalButton", "Show SEMS Portal Button", true)
                ]
            },
            {
                id: "solarPv",
                text: "Solar PV",
                icon: "wb_sunny",
                component: solarPvWidget,
                w: 1,
                h: 1,
                minW: 1,
                minH: 1,
                maxW: 2,
                maxH: 2,
                options: [
                    DashRegistry.toneOption(),
                    DashRegistry.toggle("showStrings", "Show PV1/PV2 Split", true)
                ]
            },
            {
                id: "battery",
                text: "Battery Storage",
                icon: "battery_charging_full",
                component: batteryWidget,
                w: 1,
                h: 1,
                minW: 1,
                minH: 1,
                maxW: 2,
                maxH: 2,
                options: [
                    DashRegistry.toneOption(),
                    DashRegistry.toggle("showHealth", "Show Mode & SoH", true)
                ]
            },
            {
                id: "homeLoad",
                text: "Home Load",
                icon: "home",
                component: homeLoadWidget,
                w: 1,
                h: 1,
                minW: 1,
                minH: 1,
                maxW: 2,
                maxH: 2,
                options: [
                    DashRegistry.toneOption(),
                    DashRegistry.toggle("showTemps", "Show Temperatures", true)
                ]
            },
            {
                id: "gridFlow",
                text: "Grid Connection",
                icon: "electric_bolt",
                component: gridFlowWidget,
                w: 1,
                h: 1,
                minW: 1,
                minH: 1,
                maxW: 2,
                maxH: 2,
                options: [
                    DashRegistry.toneOption(),
                    DashRegistry.toggle("showAcSpecs", "Show Voltage & Hz", true)
                ]
            },
            {
                id: "powerChart",
                text: "Intraday Power Curve",
                icon: "ssid_chart",
                component: powerChartWidget,
                w: 4,
                h: 2,
                minW: 2,
                minH: 2,
                maxW: 4,
                maxH: 4,
                options: [
                    DashRegistry.toneOption(),
                    DashRegistry.toggle("showPv", "Solar PV (W)", true),
                    DashRegistry.toggle("showLoad", "Home Load (W)", true),
                    DashRegistry.toggle("showGrid", "Grid Exchange (W)", true),
                    DashRegistry.toggle("showSoc", "Battery SoC (%)", true)
                ]
            },
            {
                id: "energySummary",
                text: "Today's Energy Breakdown",
                icon: "bolt",
                component: energySummaryWidget,
                w: 2,
                h: 2,
                minW: 2,
                minH: 1,
                maxW: 4,
                maxH: 3,
                options: [
                    DashRegistry.toneOption(),
                    DashRegistry.toggle("showBatteryEnergy", "Include Battery Charge/Discharge", true)
                ]
            },
            {
                id: "dailyHistory",
                text: "7-Day Generation History",
                icon: "bar_chart",
                component: dailyHistoryWidget,
                w: 2,
                h: 2,
                minW: 2,
                minH: 2,
                maxW: 4,
                maxH: 3,
                options: [
                    DashRegistry.toneOption(),
                    DashRegistry.choice("metric", "Chart Metric", "pv_exp", [
                        { "value": "pv_exp", "text": "PV Yield + Export Overlay" },
                        { "value": "pv", "text": "PV Generation Only" },
                        { "value": "export", "text": "Grid Export Only" },
                        { "value": "load", "text": "Home Consumption" }
                    ])
                ]
            },
            {
                id: "pvStrings",
                text: "PV Strings (PV1 / PV2)",
                icon: "solar_power",
                component: pvStringsWidget,
                w: 2,
                h: 1,
                minW: 1,
                minH: 1,
                maxW: 4,
                maxH: 2,
                options: [DashRegistry.toneOption()],
                enabled: false
            },
            {
                id: "batteryHealth",
                text: "Battery Telemetry",
                icon: "battery_saver",
                component: batteryHealthWidget,
                w: 2,
                h: 1,
                minW: 1,
                minH: 1,
                maxW: 4,
                maxH: 2,
                options: [DashRegistry.toneOption()],
                enabled: false
            },
            {
                id: "diagnostics",
                text: "Inverter & Grid Diagnostics",
                icon: "troubleshoot",
                component: diagnosticsWidget,
                w: 2,
                h: 1,
                minW: 2,
                minH: 1,
                maxW: 4,
                maxH: 2,
                options: [DashRegistry.toneOption()],
                enabled: false
            }
        ]
    }

    // =========================================================================
    // 1. System Status Hero Card
    // =========================================================================
    Component {
        id: heroWidget

        Card {
            id: heroCard
            property var widgetOptions: ({})
            readonly property bool isTall: (widgetOptions.h ?? 1) >= 2
            readonly property bool showIp: widgetOptions.showIp ?? true
            readonly property bool showPortal: widgetOptions.showPortalButton ?? true

            tone: widgetOptions.tone ?? ""
            clipContent: true

            ColumnLayout {
                anchors.fill: parent
                spacing: Theme.spacingS

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingM

                    Rectangle {
                        width: Theme.iconSizeLarge + Theme.spacingM
                        height: Theme.iconSizeLarge + Theme.spacingM
                        radius: (Theme.iconSizeLarge + Theme.spacingM) / 2
                        color: root.hasFault ? Qt.rgba(Theme.error.r, Theme.error.g, Theme.error.b, 0.16) : heroCard.chipColor
                        Layout.alignment: Qt.AlignVCenter

                        DIcon {
                            anchors.centerIn: parent
                            name: root.hasFault ? "error" : (root.isOnline ? "solar_power" : "cloud_off")
                            size: Theme.iconSize
                            color: root.hasFault ? Theme.error : (root.isOnline ? Theme.warning : heroCard.mutedColor)
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.alignment: Qt.AlignVCenter
                        spacing: Theme.spacingXXS

                        RowLayout {
                            spacing: Theme.spacingS

                            StyledText {
                                text: root.hasFault ? "GoodWe Fault Active" : (root.isOnline ? "GoodWe Solar & Battery" : "GoodWe Solar (Offline)")
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.Bold
                                color: root.hasFault ? Theme.error : heroCard.contentColor
                            }

                            Rectangle {
                                height: Theme.iconSizeSmall + Theme.spacingXXS
                                width: heroStatusLabel.implicitWidth + Theme.spacingS * 2
                                radius: height / 2
                                color: root.isOnline ? Qt.rgba(Theme.success.r, Theme.success.g, Theme.success.b, 0.16) : heroCard.chipColor
                                Layout.alignment: Qt.AlignVCenter

                                StyledText {
                                    id: heroStatusLabel
                                    anchors.centerIn: parent
                                    text: root.isOnline ? "ONLINE" : "OFFLINE"
                                    font.pixelSize: Theme.fontSizeXSmall
                                    font.weight: Font.Bold
                                    color: root.isOnline ? Theme.success : heroCard.mutedColor
                                }
                            }
                        }

                        StyledText {
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                            text: {
                                if (!root.isOnline) {
                                    if (root.faultSummary && root.faultSummary !== "System Normal")
                                        return root.faultSummary;
                                    return "Telemetry unreachable • searching LAN or poller inactive";
                                }
                                const parts = [];
                                if (root.inverterModel) parts.push(root.inverterModel);
                                if (heroCard.showIp && root.inverterIp) parts.push(root.inverterIp);
                                if (root.lastUpdated) parts.push(`Updated ${root.lastUpdated}`);
                                return parts.join(" • ");
                            }
                            font.pixelSize: Theme.fontSizeSmall
                            color: heroCard.mutedColor
                        }
                    }

                    DButton {
                        visible: heroCard.showPortal && heroCard.width >= DashMetrics.gridRowUnit * 2.8
                        Layout.alignment: Qt.AlignVCenter
                        text: "SEMS Portal"
                        iconName: "open_in_new"
                        backgroundColor: heroCard.chipColor
                        textColor: heroCard.accentColor
                        onClicked: Qt.openUrlExternally(root.semsPortalUrl)
                    }
                }

                // Expanded strip when resized to height >= 2
                RowLayout {
                    visible: heroCard.isTall
                    Layout.fillWidth: true
                    spacing: Theme.spacingS

                    Repeater {
                        model: [
                            { label: "Work Mode", val: root.workMode },
                            { label: "Grid Status", val: root.gridMode },
                            { label: "Lifetime PV", val: `${root.eTotalPvKwh} kWh` }
                        ]

                        Rectangle {
                            required property var modelData
                            Layout.fillWidth: true
                            height: Theme.iconSizeLarge + Theme.spacingS
                            radius: Theme.cornerRadius
                            color: heroCard.chipColor

                            Column {
                                anchors.centerIn: parent
                                spacing: Theme.spacingXXS
                                StyledText {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: modelData.label
                                    font.pixelSize: Theme.fontSizeXSmall
                                    color: heroCard.mutedColor
                                }
                                StyledText {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: modelData.val
                                    font.pixelSize: Theme.fontSizeSmall
                                    font.weight: Font.Bold
                                    color: heroCard.contentColor
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 2. Solar PV Metric Card
    // =========================================================================
    Component {
        id: solarPvWidget

        Card {
            id: pvCard
            property var widgetOptions: ({})
            readonly property bool isTall: (widgetOptions.h ?? 1) >= 2
            readonly property bool showStrings: widgetOptions.showStrings ?? true

            tone: widgetOptions.tone ?? ""
            clipContent: true

            ColumnLayout {
                anchors.fill: parent
                spacing: Theme.spacingXXS

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingXS

                    DIcon {
                        name: "solar_power"
                        size: Theme.iconSizeSmall
                        color: Theme.warning
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: "Solar PV"
                        font.pixelSize: Theme.fontSizeSmall
                        font.weight: Font.DemiBold
                        color: pvCard.mutedColor
                        elide: Text.ElideRight
                    }
                    StyledText {
                        text: `${root.eDayPvKwh}k`
                        font.pixelSize: Theme.fontSizeXSmall
                        font.weight: Font.Bold
                        color: Theme.warning
                    }
                }

                Item { Layout.fillHeight: true }

                StyledText {
                    Layout.fillWidth: true
                    text: root.formatWatts(root.pvPowerW)
                    font.pixelSize: Theme.fontSizeXLarge
                    font.weight: Font.Bold
                    color: root.pvPowerW > 500 ? Theme.warning : pvCard.contentColor
                    elide: Text.ElideRight
                }

                StyledText {
                    visible: pvCard.showStrings && !pvCard.isTall
                    Layout.fillWidth: true
                    text: (root.pv1PowerW > 0 || root.pv2PowerW > 0) ? `PV1 ${root.pv1PowerW}W • PV2 ${root.pv2PowerW}W` : (root.isOnline ? "Standby" : "Offline")
                    font.pixelSize: Theme.fontSizeXSmall
                    color: pvCard.mutedColor
                    elide: Text.ElideRight
                }

                ColumnLayout {
                    visible: pvCard.isTall
                    Layout.fillWidth: true
                    spacing: Theme.spacingXS

                    Repeater {
                        model: [
                            { name: "PV1", watts: root.pv1PowerW },
                            { name: "PV2", watts: root.pv2PowerW }
                        ]

                        ColumnLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 2

                            RowLayout {
                                Layout.fillWidth: true
                                StyledText {
                                    text: modelData.name
                                    font.pixelSize: Theme.fontSizeXSmall
                                    color: pvCard.mutedColor
                                }
                                Item { Layout.fillWidth: true }
                                StyledText {
                                    text: `${modelData.watts} W`
                                    font.pixelSize: Theme.fontSizeXSmall
                                    font.weight: Font.Bold
                                    color: pvCard.contentColor
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                height: Theme.spacingXS
                                radius: height / 2
                                color: pvCard.chipColor

                                Rectangle {
                                    width: parent.width * Math.min(1, modelData.watts / Math.max(1000, root.pvPowerW))
                                    height: parent.height
                                    radius: height / 2
                                    color: Theme.warning
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 3. Battery Storage Metric Card
    // =========================================================================
    Component {
        id: batteryWidget

        Card {
            id: batCard
            property var widgetOptions: ({})
            readonly property bool isTall: (widgetOptions.h ?? 1) >= 2
            readonly property bool showHealth: widgetOptions.showHealth ?? true

            tone: widgetOptions.tone ?? ""
            clipContent: true

            ColumnLayout {
                anchors.fill: parent
                spacing: Theme.spacingXXS

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingXS

                    DIcon {
                        name: root.getBatteryIcon(root.batterySoc, root.batteryChargeW > 0)
                        size: Theme.iconSizeSmall
                        color: root.batteryChargeW > 0 ? Theme.success : (root.batteryDischargeW > 0 ? Theme.info : batCard.mutedColor)
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: `Bat ${root.batterySoc}%`
                        font.pixelSize: Theme.fontSizeSmall
                        font.weight: Font.DemiBold
                        color: batCard.mutedColor
                        elide: Text.ElideRight
                    }
                    StyledText {
                        text: `${root.batteryTemp}°C`
                        font.pixelSize: Theme.fontSizeXSmall
                        color: batCard.mutedColor
                    }
                }

                Item { Layout.fillHeight: true }

                StyledText {
                    Layout.fillWidth: true
                    text: root.batteryChargeW > 0 ? `+${root.formatWatts(root.batteryChargeW)}` : (root.batteryDischargeW > 0 ? `-${root.formatWatts(root.batteryDischargeW)}` : "Idle")
                    font.pixelSize: Theme.fontSizeXLarge
                    font.weight: Font.Bold
                    color: root.batteryChargeW > 0 ? Theme.success : (root.batteryDischargeW > 0 ? Theme.info : batCard.contentColor)
                    elide: Text.ElideRight
                }

                StyledText {
                    visible: batCard.showHealth
                    Layout.fillWidth: true
                    text: `${root.batteryMode} • SoH ${root.batterySoh}%`
                    font.pixelSize: Theme.fontSizeXSmall
                    color: batCard.mutedColor
                    elide: Text.ElideRight
                }

                ColumnLayout {
                    visible: batCard.isTall
                    Layout.fillWidth: true
                    spacing: Theme.spacingXS

                    Rectangle {
                        Layout.fillWidth: true
                        height: Theme.spacingS
                        radius: height / 2
                        color: batCard.chipColor

                        Rectangle {
                            width: parent.width * Math.max(0, Math.min(1, root.batterySoc / 100.0))
                            height: parent.height
                            radius: height / 2
                            color: root.batterySoc > 20 ? Theme.success : Theme.error
                        }
                    }

                    StyledText {
                        Layout.fillWidth: true
                        text: `${root.batteryVoltage.toFixed(1)}V • ${root.batteryCurrent.toFixed(1)}A`
                        font.pixelSize: Theme.fontSizeXSmall
                        color: batCard.mutedColor
                        elide: Text.ElideRight
                    }
                }
            }
        }
    }

    // =========================================================================
    // 4. Home Load Metric Card
    // =========================================================================
    Component {
        id: homeLoadWidget

        Card {
            id: loadCard
            property var widgetOptions: ({})
            readonly property bool isTall: (widgetOptions.h ?? 1) >= 2
            readonly property bool showTemps: widgetOptions.showTemps ?? true

            tone: widgetOptions.tone ?? ""
            clipContent: true

            ColumnLayout {
                anchors.fill: parent
                spacing: Theme.spacingXXS

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingXS

                    DIcon {
                        name: "home"
                        size: Theme.iconSizeSmall
                        color: Theme.secondary
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: "Home Load"
                        font.pixelSize: Theme.fontSizeSmall
                        font.weight: Font.DemiBold
                        color: loadCard.mutedColor
                        elide: Text.ElideRight
                    }
                    StyledText {
                        text: `${root.eDayLoadKwh}k`
                        font.pixelSize: Theme.fontSizeXSmall
                        font.weight: Font.Bold
                        color: Theme.secondary
                    }
                }

                Item { Layout.fillHeight: true }

                StyledText {
                    Layout.fillWidth: true
                    text: root.formatWatts(root.houseConsumptionW)
                    font.pixelSize: Theme.fontSizeXLarge
                    font.weight: Font.Bold
                    color: Theme.secondary
                    elide: Text.ElideRight
                }

                StyledText {
                    visible: loadCard.showTemps
                    Layout.fillWidth: true
                    text: `Inv ${root.tempInverter}°C • Air ${root.tempAir}°C`
                    font.pixelSize: Theme.fontSizeXSmall
                    color: loadCard.mutedColor
                    elide: Text.ElideRight
                }

                StyledText {
                    visible: loadCard.isTall
                    Layout.fillWidth: true
                    text: {
                        if (root.houseConsumptionW <= 0)
                            return "Self-powered: 100%";
                        const selfRatio = Math.max(0, Math.min(100, Math.round(((root.houseConsumptionW - root.gridImportW) / root.houseConsumptionW) * 100)));
                        return `Self-powered: ${selfRatio}%`;
                    }
                    font.pixelSize: Theme.fontSizeXSmall
                    font.weight: Font.Bold
                    color: Theme.success
                    elide: Text.ElideRight
                }
            }
        }
    }

    // =========================================================================
    // 5. Grid Connection Metric Card
    // =========================================================================
    Component {
        id: gridFlowWidget

        Card {
            id: gridCard
            property var widgetOptions: ({})
            readonly property bool isTall: (widgetOptions.h ?? 1) >= 2
            readonly property bool showAcSpecs: widgetOptions.showAcSpecs ?? true

            tone: widgetOptions.tone ?? ""
            clipContent: true

            ColumnLayout {
                anchors.fill: parent
                spacing: Theme.spacingXXS

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingXS

                    DIcon {
                        name: "electric_bolt"
                        size: Theme.iconSizeSmall
                        color: root.gridPowerW > 0 ? Theme.success : (root.gridPowerW < 0 ? Theme.error : gridCard.mutedColor)
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: root.gridPowerW > 0 ? "Export" : (root.gridPowerW < 0 ? "Import" : "Grid")
                        font.pixelSize: Theme.fontSizeSmall
                        font.weight: Font.DemiBold
                        color: gridCard.mutedColor
                        elide: Text.ElideRight
                    }
                    StyledText {
                        text: `${root.eDayExpKwh}k`
                        font.pixelSize: Theme.fontSizeXSmall
                        font.weight: Font.Bold
                        color: Theme.success
                    }
                }

                Item { Layout.fillHeight: true }

                StyledText {
                    Layout.fillWidth: true
                    text: root.gridPowerW > 0 ? `+${root.formatWatts(root.gridPowerW)}` : (root.gridPowerW < 0 ? `-${root.formatWatts(root.gridPowerW)}` : "0 W")
                    font.pixelSize: Theme.fontSizeXLarge
                    font.weight: Font.Bold
                    color: root.gridPowerW > 0 ? Theme.success : (root.gridPowerW < 0 ? Theme.error : gridCard.contentColor)
                    elide: Text.ElideRight
                }

                StyledText {
                    visible: gridCard.showAcSpecs
                    Layout.fillWidth: true
                    text: `${root.gridVoltage.toFixed(1)}V • ${root.gridFrequency.toFixed(1)}Hz`
                    font.pixelSize: Theme.fontSizeXSmall
                    color: gridCard.mutedColor
                    elide: Text.ElideRight
                }

                StyledText {
                    visible: gridCard.isTall
                    Layout.fillWidth: true
                    text: `Exp ${root.eDayExpKwh} kWh • Imp ${root.eDayImpKwh} kWh`
                    font.pixelSize: Theme.fontSizeXSmall
                    color: gridCard.mutedColor
                    elide: Text.ElideRight
                }
            }
        }
    }

    // =========================================================================
    // 6. Intraday 4-Series Power Curve Chart Card
    // =========================================================================
    Component {
        id: powerChartWidget

        Card {
            id: chartCard
            property var widgetOptions: ({})
            readonly property bool showPv: widgetOptions.showPv ?? true
            readonly property bool showLoad: widgetOptions.showLoad ?? true
            readonly property bool showGrid: widgetOptions.showGrid ?? true
            readonly property bool showSoc: widgetOptions.showSoc ?? true

            tone: widgetOptions.tone ?? ""
            clipContent: true

            ColumnLayout {
                anchors.fill: parent
                spacing: Theme.spacingXS

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacingS

                    StyledText {
                        Layout.fillWidth: true
                        text: "Today's Power Flow & Battery"
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.Bold
                        color: chartCard.contentColor
                        elide: Text.ElideRight
                    }

                    Row {
                        spacing: Theme.spacingS
                        Layout.alignment: Qt.AlignVCenter

                        Row {
                            visible: chartCard.showPv
                            spacing: Theme.spacingXXS
                            Rectangle { width: Theme.spacingS; height: Theme.spacingS; radius: width / 2; color: Theme.warning; anchors.verticalCenter: parent.verticalCenter }
                            StyledText { text: "PV"; font.pixelSize: Theme.fontSizeXSmall; color: chartCard.contentColor }
                        }
                        Row {
                            visible: chartCard.showLoad
                            spacing: Theme.spacingXXS
                            Rectangle { width: Theme.spacingS; height: Theme.spacingS; radius: width / 2; color: Theme.secondary; anchors.verticalCenter: parent.verticalCenter }
                            StyledText { text: "Load"; font.pixelSize: Theme.fontSizeXSmall; color: chartCard.contentColor }
                        }
                        Row {
                            visible: chartCard.showGrid
                            spacing: Theme.spacingXXS
                            Rectangle { width: Theme.spacingS; height: Theme.spacingS; radius: width / 2; color: Theme.info; anchors.verticalCenter: parent.verticalCenter }
                            StyledText { text: "Grid"; font.pixelSize: Theme.fontSizeXSmall; color: chartCard.contentColor }
                        }
                        Row {
                            visible: chartCard.showSoc
                            spacing: Theme.spacingXXS
                            Rectangle { width: Theme.spacingS; height: Theme.spacingS; radius: width / 2; color: Theme.success; anchors.verticalCenter: parent.verticalCenter }
                            StyledText { text: "SoC%"; font.pixelSize: Theme.fontSizeXSmall; font.weight: Font.Bold; color: Theme.success }
                        }
                    }
                }

                Canvas {
                    id: panelCanvas
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    renderStrategy: Canvas.Cooperative

                    property var pvData: root.historyPv
                    property var loadData: root.historyLoad
                    property var gridData: root.historyGrid
                    property var socData: root.historySoc
                    property bool drawPv: chartCard.showPv
                    property bool drawLoad: chartCard.showLoad
                    property bool drawGrid: chartCard.showGrid
                    property bool drawSoc: chartCard.showSoc
                    property color textCol: chartCard.contentColor

                    onPvDataChanged: requestPaint()
                    onLoadDataChanged: requestPaint()
                    onGridDataChanged: requestPaint()
                    onSocDataChanged: requestPaint()
                    onDrawPvChanged: requestPaint()
                    onDrawLoadChanged: requestPaint()
                    onDrawGridChanged: requestPaint()
                    onDrawSocChanged: requestPaint()
                    onTextColChanged: requestPaint()
                    onWidthChanged: requestPaint()
                    onHeightChanged: requestPaint()

                    Connections {
                        target: Theme
                        function onCurrentThemeChanged() {
                            panelCanvas.requestPaint();
                        }
                    }

                    onPaint: {
                        const ctx = getContext("2d");
                        ctx.reset();
                        ctx.clearRect(0, 0, width, height);

                        const n = Math.max(
                            pvData ? pvData.length : 0,
                            loadData ? loadData.length : 0,
                            gridData ? gridData.length : 0,
                            socData ? socData.length : 0
                        );

                        if (n < 2) {
                            ctx.fillStyle = Qt.rgba(textCol.r, textCol.g, textCol.b, 0.4);
                            ctx.font = `${Theme.fontSizeSmall}px ${Theme.fontFamily || "sans-serif"}`;
                            ctx.textAlign = "center";
                            ctx.fillText("Collecting continuous intra-day telemetry points...", width / 2, height / 2);
                            return;
                        }

                        const padLeft = Theme.spacingXS;
                        const padRight = drawSoc ? (Theme.iconSizeLarge + Theme.spacingXS) : Theme.spacingXS;
                        const padTop = Theme.spacingXS;
                        const padBottom = Theme.spacingS;
                        const chartW = Math.max(10, width - padLeft - padRight);
                        const chartH = Math.max(10, height - padTop - padBottom);
                        const stepX = chartW / Math.max(1, n - 1);

                        let maxVal = 1000;
                        let minVal = 0;

                        for (let i = 0; i < n; i++) {
                            if (drawPv && pvData && pvData.length > i)
                                maxVal = Math.max(maxVal, pvData[i] || 0);
                            if (drawLoad && loadData && loadData.length > i)
                                maxVal = Math.max(maxVal, loadData[i] || 0);
                            if (drawGrid && gridData && gridData.length > i) {
                                maxVal = Math.max(maxVal, gridData[i] || 0);
                                minVal = Math.min(minVal, gridData[i] || 0);
                            }
                        }

                        maxVal = Math.ceil(maxVal * 1.1 / 500) * 500;
                        minVal = minVal < 0 ? (Math.floor(minVal * 1.1 / 500) * 500) : 0;
                        const rangeVal = Math.max(1, maxVal - minVal);

                        function getY(val) {
                            const norm = (val - minVal) / rangeVal;
                            return padTop + chartH - (norm * chartH);
                        }

                        if (minVal < 0) {
                            const yZero = getY(0);
                            ctx.strokeStyle = Qt.rgba(textCol.r, textCol.g, textCol.b, 0.2);
                            ctx.lineWidth = 1;
                            ctx.setLineDash([Theme.spacingXXS, Theme.spacingXS]);
                            ctx.beginPath();
                            ctx.moveTo(padLeft, yZero);
                            ctx.lineTo(padLeft + chartW, yZero);
                            ctx.stroke();
                            ctx.setLineDash([]);
                        }

                        if (drawPv && pvData && pvData.length >= 2) {
                            const gradPv = ctx.createLinearGradient(0, padTop, 0, padTop + chartH);
                            gradPv.addColorStop(0, Qt.rgba(Theme.warning.r, Theme.warning.g, Theme.warning.b, 0.35));
                            gradPv.addColorStop(1, Qt.rgba(Theme.warning.r, Theme.warning.g, Theme.warning.b, 0.02));

                            ctx.fillStyle = gradPv;
                            ctx.beginPath();
                            ctx.moveTo(padLeft, getY(0));
                            for (let i = 0; i < pvData.length; i++) {
                                ctx.lineTo(padLeft + (i * stepX), getY(pvData[i] || 0));
                            }
                            ctx.lineTo(padLeft + ((pvData.length - 1) * stepX), getY(0));
                            ctx.closePath();
                            ctx.fill();

                            ctx.strokeStyle = Theme.warning;
                            ctx.lineWidth = Theme.spacingXXS * 1.2;
                            ctx.beginPath();
                            for (let i = 0; i < pvData.length; i++) {
                                const px = padLeft + (i * stepX);
                                const py = getY(pvData[i] || 0);
                                i === 0 ? ctx.moveTo(px, py) : ctx.lineTo(px, py);
                            }
                            ctx.stroke();
                        }

                        if (drawLoad && loadData && loadData.length >= 2) {
                            ctx.strokeStyle = Theme.secondary;
                            ctx.lineWidth = Theme.spacingXXS;
                            ctx.setLineDash([Theme.spacingXXS, Theme.spacingXXS]);
                            ctx.beginPath();
                            for (let j = 0; j < loadData.length; j++) {
                                const px = padLeft + (j * stepX);
                                const py = getY(loadData[j] || 0);
                                j === 0 ? ctx.moveTo(px, py) : ctx.lineTo(px, py);
                            }
                            ctx.stroke();
                            ctx.setLineDash([]);
                        }

                        if (drawGrid && gridData && gridData.length >= 2) {
                            ctx.strokeStyle = Theme.info;
                            ctx.lineWidth = Theme.spacingXXS;
                            ctx.beginPath();
                            for (let k = 0; k < gridData.length; k++) {
                                const px = padLeft + (k * stepX);
                                const py = getY(gridData[k] || 0);
                                k === 0 ? ctx.moveTo(px, py) : ctx.lineTo(px, py);
                            }
                            ctx.stroke();
                        }

                        if (drawSoc && socData && socData.length >= 2) {
                            function getSocY(soc) {
                                const clamped = Math.max(0, Math.min(100, soc));
                                return padTop + chartH - ((clamped / 100.0) * chartH);
                            }

                            ctx.fillStyle = Qt.rgba(Theme.success.r, Theme.success.g, Theme.success.b, 0.9);
                            ctx.font = `${Theme.fontSizeXSmall}px ${Theme.fontFamily || "sans-serif"}`;
                            ctx.textAlign = "left";
                            ctx.fillText("100%", padLeft + chartW + Theme.spacingXXS, padTop + Theme.spacingS);
                            ctx.fillText("50%", padLeft + chartW + Theme.spacingXXS, padTop + (chartH / 2));
                            ctx.fillText("0%", padLeft + chartW + Theme.spacingXXS, padTop + chartH);

                            ctx.strokeStyle = Theme.success;
                            ctx.lineWidth = Theme.spacingXXS;
                            ctx.beginPath();
                            for (let m = 0; m < socData.length; m++) {
                                const px = padLeft + (m * stepX);
                                const py = getSocY(socData[m] || 0);
                                m === 0 ? ctx.moveTo(px, py) : ctx.lineTo(px, py);
                            }
                            ctx.stroke();
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 7. Today's Energy Breakdown Card
    // =========================================================================
    Component {
        id: energySummaryWidget

        Card {
            id: energyCard
            property var widgetOptions: ({})
            readonly property bool showBatEnergy: widgetOptions.showBatteryEnergy ?? true
            readonly property bool isCompactRow: (widgetOptions.h ?? 2) === 1

            tone: widgetOptions.tone ?? ""
            clipContent: true

            readonly property var energyItems: {
                const list = [
                    { label: "PV Yield", val: `${root.eDayPvKwh} kWh`, col: Theme.warning },
                    { label: "Home Used", val: `${root.eDayLoadKwh} kWh`, col: Theme.secondary },
                    { label: "Exported", val: `${root.eDayExpKwh} kWh`, col: Theme.success },
                    { label: "Imported", val: `${root.eDayImpKwh} kWh`, col: root.eDayImpKwh > 0 ? Theme.error : energyCard.contentColor }
                ];
                if (energyCard.showBatEnergy && !energyCard.isCompactRow) {
                    list.push({ label: "Bat Charged", val: `${root.eDayChargeKwh} kWh`, col: Theme.success });
                    list.push({ label: "Bat Discharged", val: `${root.eDayDischargeKwh} kWh`, col: Theme.info });
                }
                return list;
            }

            ColumnLayout {
                anchors.fill: parent
                spacing: Theme.spacingXS

                RowLayout {
                    Layout.fillWidth: true
                    StyledText {
                        Layout.fillWidth: true
                        text: "Today's Energy"
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.Bold
                        color: energyCard.contentColor
                        elide: Text.ElideRight
                    }
                    StyledText {
                        text: `Total ${root.eTotalPvKwh} kWh`
                        font.pixelSize: Theme.fontSizeXSmall
                        color: energyCard.mutedColor
                    }
                }

                GridLayout {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    columns: energyCard.isCompactRow ? 4 : 2
                    rowSpacing: Theme.spacingXS
                    columnSpacing: Theme.spacingXS

                    Repeater {
                        model: energyCard.energyItems

                        Rectangle {
                            required property var modelData
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            radius: Theme.cornerRadius
                            color: energyCard.chipColor

                            Column {
                                anchors.centerIn: parent
                                spacing: 2
                                StyledText {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: modelData.label
                                    font.pixelSize: Theme.fontSizeXSmall
                                    color: energyCard.mutedColor
                                }
                                StyledText {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: modelData.val
                                    font.pixelSize: Theme.fontSizeSmall
                                    font.weight: Font.Bold
                                    color: modelData.col
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 8. 7-Day Generation History Bar Chart Card
    // =========================================================================
    Component {
        id: dailyHistoryWidget

        Card {
            id: histCard
            property var widgetOptions: ({})
            readonly property string metricMode: widgetOptions.metric ?? "pv_exp"

            tone: widgetOptions.tone ?? ""
            clipContent: true

            readonly property var daysModel: root.recentDays.length > 0 ? root.recentDays : [
                { day_name: "Today", pv_kwh: root.eDayPvKwh, exp_kwh: root.eDayExpKwh, load_kwh: root.eDayLoadKwh }
            ]

            readonly property real maxKwh: {
                let m = 5.0;
                for (let i = 0; i < daysModel.length; i++) {
                    const d = daysModel[i];
                    const v = metricMode === "export" ? (d.exp_kwh || 0) : (metricMode === "load" ? (d.load_kwh || 0) : (d.pv_kwh || 0));
                    m = Math.max(m, v);
                }
                return m * 1.15;
            }

            ColumnLayout {
                anchors.fill: parent
                spacing: Theme.spacingXS

                RowLayout {
                    Layout.fillWidth: true
                    StyledText {
                        Layout.fillWidth: true
                        text: histCard.metricMode === "export" ? "7-Day Grid Export" : (histCard.metricMode === "load" ? "7-Day Home Load" : "7-Day Solar Yield")
                        font.pixelSize: Theme.fontSizeMedium
                        font.weight: Font.Bold
                        color: histCard.contentColor
                        elide: Text.ElideRight
                    }
                }

                Row {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: Theme.spacingXS

                    Repeater {
                        model: histCard.daysModel

                        Item {
                            required property var modelData
                            readonly property real primaryVal: histCard.metricMode === "export" ? (modelData.exp_kwh || 0) : (histCard.metricMode === "load" ? (modelData.load_kwh || 0) : (modelData.pv_kwh || 0))
                            readonly property color barColor: histCard.metricMode === "export" ? Theme.success : (histCard.metricMode === "load" ? Theme.secondary : Theme.warning)

                            width: (parent.width - (Theme.spacingXS * Math.max(0, histCard.daysModel.length - 1))) / Math.max(1, histCard.daysModel.length)
                            height: parent.height

                            Column {
                                anchors.fill: parent
                                spacing: Theme.spacingXXS

                                StyledText {
                                    text: `${primaryVal.toFixed(1)}`
                                    font.pixelSize: Theme.fontSizeXSmall
                                    font.weight: Font.Bold
                                    color: barColor
                                    anchors.horizontalCenter: parent.horizontalCenter
                                }

                                Item {
                                    width: parent.width
                                    height: Math.max(Theme.spacingM, parent.height - Theme.iconSizeMedium - Theme.spacingS)

                                    Rectangle {
                                        width: Math.min(Theme.iconSize, parent.width * 0.65)
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        anchors.bottom: parent.bottom
                                        height: Math.max(Theme.spacingXXS, Math.min(parent.height, (primaryVal / histCard.maxKwh) * parent.height))
                                        radius: Theme.cornerRadius / 2
                                        color: barColor

                                        Rectangle {
                                            visible: histCard.metricMode === "pv_exp" && primaryVal > 0
                                            width: parent.width
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            anchors.bottom: parent.bottom
                                            height: Math.max(0, Math.min(parent.height, ((modelData.exp_kwh || 0) / Math.max(0.1, primaryVal)) * parent.height))
                                            radius: Theme.cornerRadius / 2
                                            color: Theme.success
                                        }
                                    }
                                }

                                StyledText {
                                    text: modelData.day_name || modelData.date || "Day"
                                    font.pixelSize: Theme.fontSizeXSmall
                                    color: histCard.mutedColor
                                    anchors.horizontalCenter: parent.horizontalCenter
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 9. Optional Add-Menu Tile: PV Strings Split
    // =========================================================================
    Component {
        id: pvStringsWidget

        Card {
            id: strCard
            property var widgetOptions: ({})
            tone: widgetOptions.tone ?? ""
            title: "PV Strings"
            clipContent: true

            RowLayout {
                anchors.fill: parent
                spacing: Theme.spacingS

                Repeater {
                    model: [
                        { label: "String 1 (PV1)", watts: root.pv1PowerW },
                        { label: "String 2 (PV2)", watts: root.pv2PowerW }
                    ]

                    Rectangle {
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: Theme.cornerRadius
                        color: strCard.chipColor

                        Column {
                            anchors.centerIn: parent
                            spacing: 2
                            StyledText {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: modelData.label
                                font.pixelSize: Theme.fontSizeXSmall
                                color: strCard.mutedColor
                            }
                            StyledText {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: root.formatWatts(modelData.watts)
                                font.pixelSize: Theme.fontSizeMedium
                                font.weight: Font.Bold
                                color: modelData.watts > 0 ? Theme.warning : strCard.contentColor
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 10. Optional Add-Menu Tile: Battery Telemetry
    // =========================================================================
    Component {
        id: batteryHealthWidget

        Card {
            id: bhCard
            property var widgetOptions: ({})
            tone: widgetOptions.tone ?? ""
            title: "Battery Telemetry"
            clipContent: true

            RowLayout {
                anchors.fill: parent
                spacing: Theme.spacingXS

                Repeater {
                    model: [
                        { label: "Voltage", val: `${root.batteryVoltage.toFixed(1)} V` },
                        { label: "Current", val: `${root.batteryCurrent.toFixed(1)} A` },
                        { label: "Temp", val: `${root.batteryTemp.toFixed(1)} °C` },
                        { label: "Health", val: `${root.batterySoh}%` }
                    ]

                    Rectangle {
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: Theme.cornerRadius
                        color: bhCard.chipColor

                        Column {
                            anchors.centerIn: parent
                            spacing: 2
                            StyledText {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: modelData.label
                                font.pixelSize: Theme.fontSizeXSmall
                                color: bhCard.mutedColor
                            }
                            StyledText {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: modelData.val
                                font.pixelSize: Theme.fontSizeSmall
                                font.weight: Font.Bold
                                color: bhCard.contentColor
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // 11. Optional Add-Menu Tile: Inverter & Grid Diagnostics
    // =========================================================================
    Component {
        id: diagnosticsWidget

        Card {
            id: diagCard
            property var widgetOptions: ({})
            tone: widgetOptions.tone ?? ""
            title: "Diagnostics"
            clipContent: true

            RowLayout {
                anchors.fill: parent
                spacing: Theme.spacingXS

                Repeater {
                    model: [
                        { label: "Inv Temp", val: `${root.tempInverter}°C` },
                        { label: "Air Temp", val: `${root.tempAir}°C` },
                        { label: "Grid AC", val: `${root.gridVoltage.toFixed(0)}V / ${root.gridFrequency.toFixed(1)}Hz` },
                        { label: "Health", val: root.hasFault ? "FAULT" : (root.hasWarning ? "WARN" : "OK") }
                    ]

                    Rectangle {
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: Theme.cornerRadius
                        color: diagCard.chipColor

                        Column {
                            anchors.centerIn: parent
                            spacing: 2
                            StyledText {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: modelData.label
                                font.pixelSize: Theme.fontSizeXSmall
                                color: diagCard.mutedColor
                            }
                            StyledText {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: modelData.val
                                font.pixelSize: Theme.fontSizeSmall
                                font.weight: Font.Bold
                                color: modelData.val === "FAULT" ? Theme.error : (modelData.val === "WARN" ? Theme.warning : diagCard.contentColor)
                            }
                        }
                    }
                }
            }
        }
    }
}
