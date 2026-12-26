pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts

import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.plasma.private.mpris as Mpris
import org.kde.kirigami as Kirigami
import org.kde.plasma.workspace.dbus as DBus

import "LyricsService.js" as LyricsService

PlasmoidItem {
    id: root

    readonly property bool inPanel: Plasmoid.formFactor !== PlasmaCore.Types.Planar
    preferredRepresentation: inPanel ? compactRepresentation : fullRepresentation
    Plasmoid.backgroundHints: inPanel ? PlasmaCore.Types.DefaultBackground : PlasmaCore.Types.NoBackground
    toolTipMainText: inPanel && currentPanelLyric ? currentPanelLyric
                     : trackTitle || i18n("Better Lyrics")
    toolTipSubText: !cfgEnabled ? ""
                    : inPanel && currentPanelLyric ? trackTitle + (trackArtist ? " — " + trackArtist : "")
                    : trackArtist || (isLoadingLyrics ? i18n("Loading lyrics") : "")
    Plasmoid.contextualActions: [
        PlasmaCore.Action {
            text: root.cfgEnabled ? i18n("Stop Better Lyrics") : i18n("Start Better Lyrics")
            icon.name: root.cfgEnabled ? "media-playback-stop" : "media-playback-start"
            onTriggered: root.setEnabledForThisMode(!root.cfgEnabled)
        }
    ]

    Layout.fillWidth: true
    Layout.fillHeight: true
    Layout.minimumWidth: inPanel ? 24 : 200
    Layout.minimumHeight: inPanel ? 24 : 40

    property bool globalStateReady: false
    property bool globalEnabled: false
    property int globalRevision: -1
    readonly property string globalControlScriptPath: decodeURIComponent(
        Qt.resolvedUrl("global_control.py").toString().replace(/^file:\/\//, ""))

    function unwrapDbusString(reply) {
        if (!reply || reply.value === undefined || reply.value === null) return "";
        const val = reply.value && reply.value.value !== undefined ? reply.value.value : reply.value;
        return val === undefined || val === null ? "" : String(val);
    }

    function applyGlobalStateJson(raw) {
        try {
            const state = JSON.parse(String(raw).trim());
            if (typeof state.enabled !== "boolean" || !Number.isInteger(state.revision)
                    || state.revision < root.globalRevision) return false;
            root.globalRevision = state.revision;
            root.globalEnabled = state.enabled;
            root.globalStateReady = true;
            return true;
        } catch (error) {
            return false;
        }
    }

    function globalControlCommand(value) {
        return "python3 '" + globalControlScriptPath.replace(/'/g, "'\\''") + "'"
            + (value === undefined ? "" : " --set " + (value ? "true" : "false"));
    }

    function refreshGlobalEnabled() {
        DBus.SessionBus.asyncCall({
            service: "org.kde.plasma.BetterLyrics.Control",
            path: "/org/kde/plasma/BetterLyrics/Control",
            iface: "org.kde.plasma.BetterLyrics.Control",
            member: "GetState"
        }, function(reply) {
            if (!root.applyGlobalStateJson(root.unwrapDbusString(reply))) {
                globalControlReader.run(globalControlCommand());
            }
        }, function() {
            globalControlReader.run(globalControlCommand());
        });
    }

    function setGlobalEnabled(value) {
        DBus.SessionBus.asyncCall({
            service: "org.kde.plasma.BetterLyrics.Control",
            path: "/org/kde/plasma/BetterLyrics/Control",
            iface: "org.kde.plasma.BetterLyrics.Control",
            member: "SetEnabled",
            arguments: [!!value]
        }, function(reply) {
            if (!root.applyGlobalStateJson(root.unwrapDbusString(reply))) {
                globalControlReader.run(globalControlCommand(value));
            }
        }, function() {
            globalControlReader.run(globalControlCommand(value));
        });
    }

    function setEnabledForThisMode(value) {
        if (cfgFollowsGlobal) setGlobalEnabled(value);
        else Plasmoid.configuration.enabled = value;
    }

    RunCommand {
        id: globalControlReader
        onExited: (cmd, exitCode, exitStatus, stdout, stderr) => {
            if (exitCode !== 0) return;
            root.applyGlobalStateJson(stdout);
        }
    }

    DBus.SignalWatcher {
        enabled: root.cfgFollowsGlobal
        busType: DBus.BusType.Session
        service: "org.kde.plasma.BetterLyrics.Control"
        path: "/org/kde/plasma/BetterLyrics/Control"
        iface: "org.kde.plasma.BetterLyrics.Control"
        function dbusStateChanged(enabled, revision) {
            root.refreshGlobalEnabled();
        }
        function dbusLyricsReady(key, payloadJson) {}
    }

    DBus.SignalWatcher {
        busType: DBus.BusType.Session
        service: "org.kde.plasma.BetterLyrics.Control"
        path: "/org/kde/plasma/BetterLyrics/Control"
        iface: "org.kde.plasma.BetterLyrics.Control"
        function dbusLyricsReady(key, payloadJson) {
            // The Plasma D-Bus decoder exposes strings as variant wrappers.
            // Convert before strict key comparison and JSON parsing.
            try { root.sharedPhaseResult(String(key), JSON.parse(String(payloadJson))); }
            catch (error) {}
        }
        function dbusStateChanged(enabled, revision) {}
    }

    Mpris.Mpris2Model {
        id: mpris2Model
    }

    // Robust player resolution: dynamically prioritize whichever player is actively playing
    readonly property var player: {
        const containerRole = Qt.UserRole + 1;
        for (let i = 1; i < mpris2Model.rowCount(); i++) {
            const candidate = mpris2Model.data(mpris2Model.index(i, 0), containerRole);
            if (candidate && candidate.playbackStatus === Mpris.PlaybackStatus.Playing
                    && (candidate.track || candidate.artist)) {
                return candidate;
            }
        }
        const current = mpris2Model.currentPlayer;
        if (current && (current.track || current.artist)) {
            return current;
        }
        return null;
    }

    readonly property bool isPlaying: player ? player.playbackStatus === Mpris.PlaybackStatus.Playing : false
    readonly property string trackTitle: player?.track || ""
    readonly property string trackArtist: player?.artist || ""
    readonly property string trackAlbum: player?.album || ""
    readonly property string trackArtUrl: player?.artUrl || ""
    readonly property double trackDuration: (player?.length || 0) / 1000000 // seconds
    property string trackUrl: ""

    // Configuration properties
    readonly property bool cfgFollowsGlobal: Plasmoid.configuration.followGlobalEnabled !== false
    readonly property bool cfgEnabled: cfgFollowsGlobal
                                       ? globalStateReady && globalEnabled
                                       : Plasmoid.configuration.enabled !== false
    onCfgFollowsGlobalChanged: {
        if (cfgFollowsGlobal) refreshGlobalEnabled();
    }
    readonly property string cfgFontFamily: {
        const configured = Plasmoid.configuration.fontFamily || "Noto Sans";
        const candidates = configured.split(",");
        const installed = Qt.fontFamilies();
        // Accept old CSS-like lists, but pass one real family to QML.
        for (let i = 0; i < candidates.length; i++) {
            const candidate = candidates[i].trim();
            if (installed.indexOf(candidate) >= 0) return candidate;
        }
        return "Noto Sans";
    }
    readonly property int cfgFontSize: Plasmoid.configuration.fontSize || 24
    readonly property bool cfgFontBold: Plasmoid.configuration.fontBold !== undefined ? Plasmoid.configuration.fontBold : true
    readonly property bool cfgFontItalic: Plasmoid.configuration.fontItalic || false
    readonly property bool cfgUseAlbumColor: Plasmoid.configuration.useAlbumColor !== undefined ? Plasmoid.configuration.useAlbumColor : true
    readonly property color cfgCustomFontColor: Plasmoid.configuration.customFontColor || "#FFFFFF"
    readonly property int cfgTimingOffsetMs: {
        const stored = Plasmoid.configuration.timingOffsetMs !== undefined
                     ? Plasmoid.configuration.timingOffsetMs : -150;
        return (Plasmoid.configuration.timingOffsetSemanticsVersion || 0) >= 1
             ? stored : -stored;
    }
    readonly property bool cfgEnableWobble: Plasmoid.configuration.enableWobble !== undefined ? Plasmoid.configuration.enableWobble : true
    readonly property bool cfgEnableShadow: Plasmoid.configuration.enableShadow !== undefined ? Plasmoid.configuration.enableShadow : true
    readonly property bool cfgEnableRomanization: Plasmoid.configuration.enableRomanization !== undefined
                                                   ? Plasmoid.configuration.enableRomanization : true
    readonly property real cfgRomanizationOpacity: Plasmoid.configuration.romanizationOpacity !== undefined
                                                    ? Plasmoid.configuration.romanizationOpacity : 0.72
    readonly property bool cfgRomanizationPrimary: Plasmoid.configuration.romanizationPrimary !== undefined
                                                    ? Plasmoid.configuration.romanizationPrimary : false
    readonly property bool cfgShowBothScripts: Plasmoid.configuration.showBothScripts !== false
    // Shared MediaHub album color & track URL (single source of truth; avoids
    // per-widget Kirigami.ImageColors on 1200x1200 artwork and subprocess polling).
    property color sharedAlbumArtColor: Kirigami.Theme.highlightColor
    property bool sharedAlbumArtReady: false
    property int colorLookupGeneration: 0
    property int colorRetryCount: 0
    property int colorInFlightGeneration: -1

    function expectedColorKey() {
        return encodeURIComponent(trackTitle + "\u001f" + trackArtist
                                  + "\u001f" + trackArtUrl).replace(/'/g, "%27");
    }

    function applyHubColorJson(raw) {
        if (root.inPanel || !root.cfgEnabled || !root.cfgUseAlbumColor) return;
        try {
            const record = JSON.parse(String(raw));
            const picked = record.raw_color || record.color;
            const expectedKey = root.expectedColorKey();
            if (/^#[0-9a-fA-F]{6}$/.test(picked) && picked.toLowerCase() !== "#202326"
                    && (!record.source_key || !expectedKey || record.source_key === expectedKey)) {
                root.sharedAlbumArtColor = picked;
                root.sharedAlbumArtReady = true;
            }
        } catch (error) {}
    }

    function applyHubStateJson(raw) {
        if (!root.cfgEnabled) return;
        try {
            const state = JSON.parse(String(raw));
            if (state.url && state.title === root.trackTitle
                    && (!root.trackArtist || state.artist === root.trackArtist)
                    && state.url !== root.trackUrl) {
                root.trackUrl = state.url;
            }
            if (!root.inPanel && root.cfgUseAlbumColor && state.colorReady) {
                const picked = state.rawColor || state.color;
                const expectedKey = root.expectedColorKey();
                if (/^#[0-9a-fA-F]{6}$/.test(picked) && picked.toLowerCase() !== "#202326"
                        && (!state.sourceKey || !expectedKey || state.sourceKey === expectedKey)) {
                    root.sharedAlbumArtColor = picked;
                    root.sharedAlbumArtReady = true;
                }
            }
        } catch (error) {}
    }

    DBus.SignalWatcher {
        enabled: root.cfgEnabled
        busType: DBus.BusType.Session
        service: "org.vitopalmieri.MediaHub"
        path: "/org/vitopalmieri/MediaHub"
        iface: "org.vitopalmieri.MediaHub"
        function dbusColorChanged(colorJson) {
            root.applyHubColorJson(colorJson);
        }
        function dbusStateChanged(stateJson) {
            root.applyHubStateJson(stateJson);
        }
    }

    function scheduleColorLookup() {
        colorLookupGeneration += 1;
        colorRetryCount = 0;
        colorRetryTimer.stop();
        sharedAlbumArtReady = false;
        if (!inPanel && cfgEnabled && isPlaying && cfgUseAlbumColor) {
            refreshAlbumColor();
        }
    }

    function refreshAlbumColor() {
        if (inPanel || !cfgEnabled || !isPlaying || !cfgUseAlbumColor) return;
        const generation = colorLookupGeneration;
        const key = expectedColorKey();
        DBus.SessionBus.asyncCall({
            service: "org.vitopalmieri.MediaHub",
            path: "/org/vitopalmieri/MediaHub",
            iface: "org.vitopalmieri.MediaHub",
            member: "GetColor",
            arguments: [key]
        }, function(reply) {
            if (!root.cfgEnabled || generation !== root.colorLookupGeneration) return;
            const raw = root.unwrapDbusString(reply);
            if (raw) root.applyHubColorJson(raw);
        }, function() {
            // Fallback to file reader only if MediaHub D-Bus service is unavailable.
            if (root.colorInFlightGeneration === generation || generation !== root.colorLookupGeneration) return;
            root.colorInFlightGeneration = generation;
            sharedColorReader.run("python3 '" + sharedColorScriptPath.replace(/'/g, "'\\''")
                                  + "' '" + key + "' --generation " + generation);
        });
    }

    RunCommand {
        id: sharedColorReader
        onExited: (cmd, exitCode, exitStatus, stdout, stderr) => {
            const match = cmd.match(/ --generation (\d+)$/);
            const generation = match ? Number(match[1]) : -1;
            if (root.colorInFlightGeneration === generation) root.colorInFlightGeneration = -1;
            if (!root.cfgEnabled || generation !== root.colorLookupGeneration) return;
            try {
                const record = JSON.parse(stdout.trim());
                if (/^#[0-9a-fA-F]{6}$/.test(record.color)
                        && record.source_key === root.expectedColorKey()) {
                    root.sharedAlbumArtColor = record.color;
                    root.sharedAlbumArtReady = true;
                }
            } catch (error) {}
            if (!root.sharedAlbumArtReady && root.colorRetryCount < 3) {
                const delays = [500, 1500, 3000];
                colorRetryTimer.interval = delays[root.colorRetryCount++];
                colorRetryTimer.restart();
            }
        }
    }

    Timer {
        id: colorRetryTimer
        interval: 500
        onTriggered: root.refreshAlbumColor()
    }

    // Track URL lookup via MediaHub D-Bus (with get_track_url.py fallback only on D-Bus error)
    property int trackUrlLookupGeneration: 0
    property int trackUrlRetryCount: 0
    property int trackUrlInFlightGeneration: -1

    RunCommand {
        id: trackUrlReader
        onExited: (cmd, exitCode, exitStatus, stdout, stderr) => {
            const match = cmd.match(/ --generation (\d+)$/);
            const generation = match ? Number(match[1]) : -1;
            if (root.trackUrlInFlightGeneration === generation) root.trackUrlInFlightGeneration = -1;
            if (!root.cfgEnabled || generation !== root.trackUrlLookupGeneration) return;
            const val = stdout.trim();
            if (val && val !== root.trackUrl) {
                root.trackUrl = val;
            }
            if (!val && root.trackUrlRetryCount < 3) {
                const delays = [500, 1000, 2000];
                trackUrlRetryTimer.interval = delays[root.trackUrlRetryCount++];
                trackUrlRetryTimer.restart();
            }
        }
    }

    function scheduleTrackUrlLookup(clearKnown) {
        trackUrlLookupGeneration += 1;
        trackUrlRetryCount = 0;
        trackUrlRetryTimer.stop();
        if (clearKnown !== false) trackUrl = "";
        if (cfgEnabled && isPlaying && trackTitle) {
            refreshTrackUrl();
        }
    }

    function refreshTrackUrl() {
        if (!cfgEnabled || !isPlaying || !trackTitle) return;
        const generation = trackUrlLookupGeneration;
        const pid = Math.max(0, Number(player?.instancePid || 0));
        DBus.SessionBus.asyncCall({
            service: "org.vitopalmieri.MediaHub",
            path: "/org/vitopalmieri/MediaHub",
            iface: "org.vitopalmieri.MediaHub",
            member: "GetTrackUrl",
            arguments: [trackTitle, trackArtist, new DBus.int32(pid)]
        }, function(reply) {
            if (!root.cfgEnabled || generation !== root.trackUrlLookupGeneration) return;
            const val = root.unwrapDbusString(reply).trim();
            if (val && val !== root.trackUrl) {
                root.trackUrl = val;
            }
        }, function() {
            if (root.trackUrlInFlightGeneration === generation || generation !== root.trackUrlLookupGeneration) return;
            const encodedTitle = encodeURIComponent(trackTitle).replace(/'/g, "%27");
            const encodedArtist = encodeURIComponent(trackArtist).replace(/'/g, "%27");
            root.trackUrlInFlightGeneration = generation;
            trackUrlReader.run("python3 '" + trackUrlScriptPath.replace(/'/g, "'\\''") + "' '"
                               + encodedTitle + "' '" + encodedArtist + "' --generation "
                               + generation + " --pid " + pid);
        });
    }

    Timer {
        id: trackUrlRetryTimer
        interval: 500
        onTriggered: root.refreshTrackUrl()
    }

    readonly property color albumArtBaseColor: sharedAlbumArtReady
                                                ? sharedAlbumArtColor
                                                : Kirigami.Theme.highlightColor
    readonly property var albumArtBrightness: Kirigami.ColorUtils.brightnessForColor(albumArtBaseColor)
    readonly property color readableAlbumColor: Kirigami.ColorUtils.tintWithAlpha(
                                                     albumArtBaseColor,
                                                     albumArtBrightness === Kirigami.ColorUtils.Dark ? "white" : "black",
                                                     0.36)

    // Preserve the cover hue, but move very dark/light averages far enough
    // toward contrast that they remain readable over arbitrary wallpapers.
    readonly property color activeLyricColor: {
        if (!cfgUseAlbumColor) {
            return cfgCustomFontColor;
        }
        return readableAlbumColor;
    }

    readonly property color inactiveLyricColor: {
        return Qt.rgba(activeLyricColor.r, activeLyricColor.g, activeLyricColor.b, 0.58);
    }

    // Playback state tracking
    property double currentTrackPositionMs: 0
    property double lastMprisPositionMs: 0
    property double lastUpdateTime: 0
    property double positionAnchorMs: 0
    property double positionAnchorTime: 0
    property double positionPlaybackRate: 1
    property bool positionClockInitialized: false
    property bool awaitingTrackPositionSample: false
    property bool positionIsQuantized: false
    property bool positionNeedsCalibration: false
    property double calibrationStartedAt: 0
    property double calibrationBaseSampleMs: -1
    property double calibrationLastPollAt: 0

    // Positive settings delay lyrics; negative settings advance them. This is
    // the same direction used by Better Lyrics' browser extension.
    readonly property double adjustedPositionMs: LyricsService.adjustedPositionMs(
                                                   currentTrackPositionMs, cfgTimingOffsetMs)

    // Lyrics data
    property var lyricsList: []
    property var lyricsMaxPrevEndMs: []
    property string lyricsSource: ""
    property string lyricsSyncType: ""
    property bool isLoadingLyrics: false
    property int activeLineIndex: -1
    readonly property string currentPanelLyric: {
        if (!cfgEnabled || !isPlaying || activeLineIndex < 0
                || activeLineIndex >= lyricsList.length) return "";
        const line = lyricsList[activeLineIndex];
        if (line.isUnsynced) return "";
        if (line.isInstrumental) return i18n("Instrumental");
        return cfgEnableRomanization && cfgRomanizationPrimary && line.romanization
            ? line.romanization : (line.words || "");
    }
    readonly property bool activeLineHasParts: {
        if (activeLineIndex < 0 || activeLineIndex >= lyricsList.length) return false;
        const line = lyricsList[activeLineIndex];
        const swapRomanization = cfgEnableRomanization && cfgRomanizationPrimary
                                 && !!(line.romanization || "").trim();
        if (swapRomanization || !line.parts?.length) return false;
        const lastPart = line.parts[line.parts.length - 1];
        const fillEnd = Math.max(line.startTimeMs + line.durationMs,
                                 (lastPart.startTimeMs || 0) + (lastPart.durationMs || 0));
        return adjustedPositionMs >= line.startTimeMs && adjustedPositionMs < fillEnd;
    }

    property string lastLoadedTrackKey: ""
    property string lastFetchedTitle: ""
    property string lastFetchedArtist: ""
    property string lastFetchedUrl: ""
    property int lastFetchedPlayerPid: 0
    property int requestGeneration: 0
    property int backendQuality: -1
    property int backendResultRevision: 0
    property bool legacyFallbackStarted: false
    property int pendingBackendPhases: 0
    property string sharedLookupKey: ""
    property var sharedCompletedPhases: ({})
    property bool sharedLookupActive: false

    function sharedLookupCommand(key) {
        return globalControlCommand() + " --lookup"
            + " --key '" + encodedArgument(key) + "'"
            + " --title '" + encodedArgument(trackTitle) + "'"
            + " --artist '" + encodedArgument(trackArtist) + "'"
            + " --album '" + encodedArgument(trackAlbum) + "'"
            + " --duration " + Math.max(0, trackDuration)
            + " --video-id '" + encodedArgument(LyricsService.extractVideoId(trackUrl)) + "'";
    }

    function sharedPhaseResult(key, payload) {
        if (!sharedLookupActive || !cfgEnabled || key !== sharedLookupKey
                || !payload || !payload.phase
                || sharedCompletedPhases[payload.phase]) return;
        const completed = Object.assign({}, sharedCompletedPhases);
        completed[payload.phase] = true;
        sharedCompletedPhases = completed;
        const localPayload = Object.assign({}, payload, {requestToken: String(requestGeneration)});
        if (!applyBackendResult(localPayload) && payload.phase === "fast" && payload.error)
            startLegacyFallback(String(requestGeneration));
        pendingBackendPhases = Math.max(0, pendingBackendPhases - 1);
        if (pendingBackendPhases === 0 && !legacyFallbackStarted) isLoadingLyrics = false;
    }

    function startLocalBackendSearch() {
        sharedLookupActive = false;
        const token = String(requestGeneration);
        fastLyricsReader.run(backendCommand("fast", token));
        richLyricsReader.run(backendCommand("rich", token));
        if (LyricsService.extractVideoId(trackUrl)) {
            youtubeLyricsReader.run(backendCommand("youtube", token));
            browserBridgeReader.run(backendCommand("bridge", token));
        }
    }

    RunCommand {
        id: sharedLyricsReader
        onExited: (cmd, exitCode, exitStatus, stdout, stderr) => {
            const keyMatch = cmd.match(/--key '([^']+)'/);
            const key = keyMatch ? decodeURIComponent(keyMatch[1]) : "";
            if (!root.sharedLookupActive || key !== root.sharedLookupKey) return;
            try {
                if (exitCode !== 0) throw new Error("Shared lookup failed");
                const response = JSON.parse(stdout.trim());
                if (response.key !== key || !Array.isArray(response.results)
                        || response.expected !== root.pendingBackendPhases +
                            Object.keys(root.sharedCompletedPhases).length)
                    throw new Error("Invalid shared lookup response");
                for (const payload of response.results) root.sharedPhaseResult(key, payload);
            } catch (error) {
                root.sharedLookupActive = false;
                root.pendingBackendPhases = LyricsService.extractVideoId(root.trackUrl) ? 4 : 2;
                root.startLocalBackendSearch();
            }
        }
    }

    function backendPhaseDone(cmd) {
        const match = cmd.match(/--request-token '([^']+)'/);
        if (!match || match[1] !== String(requestGeneration)) return;
        pendingBackendPhases = Math.max(0, pendingBackendPhases - 1);
        if (pendingBackendPhases === 0 && !legacyFallbackStarted) isLoadingLyrics = false;
    }

    readonly property string backendScriptPath: decodeURIComponent(
        Qt.resolvedUrl("lyrics_service.py").toString().replace(/^file:\/\//, ""))
    readonly property string trackUrlScriptPath: decodeURIComponent(
        Qt.resolvedUrl("get_track_url.py").toString().replace(/^file:\/\//, ""))
    readonly property string sharedColorScriptPath: decodeURIComponent(
        Qt.resolvedUrl("read_album_color.py").toString().replace(/^file:\/\//, ""))

    function encodedArgument(value) {
        // Percent encoding leaves only shell-safe ASCII after also escaping the
        // apostrophe which encodeURIComponent intentionally preserves.
        return encodeURIComponent(value || "").replace(/'/g, "%27");
    }

    function backendCommand(phase, token) {
        return "python3 '" + backendScriptPath.replace(/'/g, "'\\''") + "'"
            + " --phase " + phase
            + " --title '" + encodedArgument(trackTitle) + "'"
            + " --artist '" + encodedArgument(trackArtist) + "'"
            + " --album '" + encodedArgument(trackAlbum) + "'"
            + " --duration " + Math.max(0, trackDuration)
            + " --video-id '" + encodedArgument(LyricsService.extractVideoId(trackUrl)) + "'"
            + " --request-token '" + token + "'";
    }

    function applyBackendResult(payload) {
        if (!cfgEnabled || !payload || payload.requestToken !== String(requestGeneration)
                || !payload.ok || !payload.result || !payload.result.lines
                || payload.result.lines.length === 0) {
            return false;
        }
        const result = payload.result;
        const quality = Number(result.quality || 0);
        if (quality < backendQuality) return true;
        backendQuality = quality;
        backendResultRevision += 1;
        lyricsList = result.lines.slice(0);
        lyricsSource = result.source || "";
        lyricsSyncType = result.syncType || "";
        isLoadingLyrics = false;
        refreshTimeline();
        if (cfgEnableRomanization) {
            const expectedGeneration = requestGeneration;
            const expectedRevision = backendResultRevision;
            LyricsService.enrichRomanization(result, LyricsService.extractVideoId(trackUrl), function(err, enriched) {
                if (!err && expectedGeneration === requestGeneration
                        && backendResultRevision === expectedRevision && enriched?.lines) {
                    lyricsList = enriched.lines.slice(0);
                    refreshTimeline();
                }
            });
        }
        return true;
    }

    function startLegacyFallback(token) {
        if (!cfgEnabled || legacyFallbackStarted || backendQuality >= 0
                || token !== String(requestGeneration)) return;
        legacyFallbackStarted = true;
        const expectedGeneration = requestGeneration;
        const expectedKey = lastLoadedTrackKey;
        LyricsService.fetchLyrics(trackTitle, trackArtist, trackAlbum, trackDuration,
                                  trackUrl, cfgEnableRomanization, function(err, result) {
            if (expectedGeneration !== requestGeneration || expectedKey !== lastLoadedTrackKey) return;
            isLoadingLyrics = false;
            if (!err && result?.lines?.length && backendQuality < 0) {
                lyricsList = result.lines.slice(0);
                lyricsSource = result.source || "";
                lyricsSyncType = result.syncType || "";
                refreshTimeline();
            } else if (backendQuality < 0 && (err || !result?.lines?.length)) {
                lyricsList = [];
            }
        });
    }

    RunCommand {
        id: fastLyricsReader
        onExited: (cmd, exitCode, exitStatus, stdout, stderr) => {
            let payload = null;
            try { payload = JSON.parse(stdout.trim()); } catch (error) {}
            const tokenMatch = cmd.match(/--request-token '([^']+)'/);
            const token = payload?.requestToken || (tokenMatch ? tokenMatch[1] : "");
            if (!root.applyBackendResult(payload) && (!payload || payload.error)) {
                root.startLegacyFallback(token);
            }
            root.backendPhaseDone(cmd);
        }
    }

    RunCommand {
        id: richLyricsReader
        onExited: (cmd, exitCode, exitStatus, stdout, stderr) => {
            try { root.applyBackendResult(JSON.parse(stdout.trim())); } catch (error) {}
            root.backendPhaseDone(cmd);
        }
    }

    RunCommand {
        id: youtubeLyricsReader
        onExited: (cmd, exitCode, exitStatus, stdout, stderr) => {
            try { root.applyBackendResult(JSON.parse(stdout.trim())); } catch (error) {}
            root.backendPhaseDone(cmd);
        }
    }

    RunCommand {
        id: browserBridgeReader
        onExited: (cmd, exitCode, exitStatus, stdout, stderr) => {
            try { root.applyBackendResult(JSON.parse(stdout.trim())); } catch (error) {}
            root.backendPhaseDone(cmd);
        }
    }

    // Disappear completely if song is paused OR if lyrics weren't found
    readonly property bool shouldBeVisible: root.cfgEnabled && root.isPlaying && root.lyricsList.length > 0

    // Smooth karaoke locally; querying DBus every frame is expensive and can
    // stall Plasma when a remote MPRIS player is slow.
    function resetPositionClock(positionMs, now) {
        const safePosition = Math.max(0, Number(positionMs) || 0);
        positionAnchorMs = safePosition;
        positionAnchorTime = now;
        currentTrackPositionMs = safePosition;
        lastMprisPositionMs = safePosition;
        lastUpdateTime = now;
        positionPlaybackRate = Math.max(0.1, Number(player?.rate || 1));
        positionClockInitialized = true;
        awaitingTrackPositionSample = false;
    }

    function projectPositionAt(now) {
        if (!positionClockInitialized) return 0;
        const projected = positionAnchorMs + Math.max(0, now - positionAnchorTime) * positionPlaybackRate;
        return trackDuration > 0 ? Math.min(projected, trackDuration * 1000) : projected;
    }

    function startPositionCalibration(now) {
        if (!cfgEnabled || !isPlaying) return;
        const ts = now || Date.now();
        positionNeedsCalibration = true;
        calibrationStartedAt = ts;
        calibrationBaseSampleMs = -1;
        calibrationLastPollAt = ts;
    }

    function stopPositionCalibration() {
        positionNeedsCalibration = false;
        calibrationBaseSampleMs = -1;
    }

    function reanchorForTrack() {
        if (!cfgEnabled || !isPlaying) return;
        const now = Date.now();
        positionIsQuantized = false;
        resetPositionClock((player?.position || 0) / 1000.0, now);
        awaitingTrackPositionSample = true;
        startPositionCalibration(now);
        player?.updatePosition();
    }

    function updatePositionClock(now, force) {
        const sample = Math.max(0, Number(root.player?.position || 0) / 1000.0);
        const wholeSecond = LyricsService.isWholeSecondSample(sample);
        if (!wholeSecond) {
            positionIsQuantized = false;
            if (positionNeedsCalibration) stopPositionCalibration();
        }

        if (positionNeedsCalibration && wholeSecond && !force) {
            if (calibrationBaseSampleMs < 0) {
                calibrationBaseSampleMs = sample;
            } else if (sample > calibrationBaseSampleMs && sample - calibrationBaseSampleMs <= 2000) {
                // Caught an exact floor(t) -> floor(t)+1s transition; anchor to
                // the midpoint of the short calibration poll window (~±20ms).
                const halfPoll = calibrationLastPollAt > 0
                    ? Math.min(40, Math.max(0, (now - calibrationLastPollAt) / 2))
                    : 20;
                const rate = Math.max(0.1, Number(player?.rate || positionPlaybackRate || 1));
                positionIsQuantized = true;
                stopPositionCalibration();
                resetPositionClock(sample + halfPoll * rate, now);
                return;
            } else if (sample !== calibrationBaseSampleMs) {
                // Seeked while calibrating; restart boundary capture from the new position.
                calibrationBaseSampleMs = sample;
                calibrationStartedAt = now;
                resetPositionClock(sample, now);
                return;
            }
        }

        if (force || !positionClockInitialized) {
            resetPositionClock(sample, now);
            return;
        }

        const projected = projectPositionAt(now);
        if (sample !== lastMprisPositionMs) {
            const corrected = positionIsQuantized
                ? LyricsService.reconcileQuantizedPositionMs(projected, sample, 45, 1200)
                : LyricsService.reconcilePositionMs(projected, sample, 45, 1200);
            const snapped = Math.abs(corrected - projected) > 45;
            positionAnchorMs = corrected;
            positionAnchorTime = now;
            currentTrackPositionMs = corrected;
            lastMprisPositionMs = sample;
            lastUpdateTime = now;
            if (snapped && wholeSecond) {
                startPositionCalibration(now);
            }
        } else {
            currentTrackPositionMs = projected;
        }
    }

    function scheduleTimelineWake() {
        timelineWakeTimer.stop();
        if (!cfgEnabled || !isPlaying || lyricsList.length === 0 || activeLineHasParts) return;

        const now = Date.now();
        const position = LyricsService.adjustedPositionMs(projectPositionAt(now), cfgTimingOffsetMs);
        const delay = LyricsService.nextTimelineDelayMs(lyricsList, activeLineIndex,
                                                        position, player?.rate || 1);
        if (delay > 0) {
            timelineWakeTimer.interval = delay;
            timelineWakeTimer.start();
        }
    }

    function refreshTimeline() {
        if (!cfgEnabled || !isPlaying || lyricsList.length === 0) {
            timelineWakeTimer.stop();
            if (lyricsList.length === 0) activeLineIndex = -1;
            return;
        }
        const now = Date.now();
        if (!positionClockInitialized) {
            resetPositionClock((player?.position || 0) / 1000.0, now);
        } else {
            updatePositionClock(now, false);
        }
        updateActiveLine();
        scheduleTimelineWake();
    }

    Timer {
        id: positionTimer
        interval: 33
        running: root.cfgEnabled && root.isPlaying && root.activeLineHasParts
                 && (!root.inPanel || root.expanded)
        repeat: true
        onTriggered: {
            root.updatePositionClock(Date.now(), false);
            root.updateActiveLine();
        }
    }

    // Short-lived boundary probe for whole-second MPRIS players (Firefox/Zen).
    // Runs for at most ~1.6s on track start, resume, or seek until one integer
    // second transition is observed, then stops completely.
    Timer {
        id: positionCalibrationTimer
        interval: 40
        running: root.cfgEnabled && root.isPlaying && root.positionNeedsCalibration
        repeat: true
        onTriggered: {
            const now = Date.now();
            const rate = Math.max(0.1, root.positionPlaybackRate || 1);
            const maxWindowMs = Math.min(6000, Math.ceil(1600 / rate));
            if (now - root.calibrationStartedAt > maxWindowMs) {
                root.stopPositionCalibration();
                return;
            }
            root.calibrationLastPollAt = now;
            root.player?.updatePosition();
            root.updatePositionClock(now, false);
        }
    }

    Timer {
        id: positionProbeTimer
        interval: 1000
        running: root.cfgEnabled && root.isPlaying && root.lyricsList.length > 0
                 && (!root.inPanel || root.expanded
                     || Plasmoid.formFactor === PlasmaCore.Types.Horizontal)
        repeat: true
        onTriggered: {
            root.player?.updatePosition();
            root.refreshTimeline();
        }
    }

    Timer {
        id: timelineWakeTimer
        interval: 1000
        onTriggered: root.refreshTimeline()
    }

    Connections {
        target: root.player
        ignoreUnknownSignals: true
        function onMetadataChanged() {
            root.reanchorForTrack();
            root.scheduleTrackUrlLookup(false);
            root.refreshTimeline();
        }
        function onPositionChanged() {
            if (!root.cfgEnabled || !root.isPlaying) return;
            const now = Date.now();
            if (root.awaitingTrackPositionSample) {
                const sample = Math.max(0, Number(root.player?.position || 0) / 1000.0);
                root.awaitingTrackPositionSample = false;
                if (root.positionNeedsCalibration && LyricsService.isWholeSecondSample(sample)
                        && root.calibrationBaseSampleMs >= 0
                        && sample > root.calibrationBaseSampleMs
                        && sample - root.calibrationBaseSampleMs <= 2000) {
                    // Initial refresh matched cached position, so this first
                    // signal IS the k -> k+1s calibration boundary.
                    root.updatePositionClock(now, false);
                } else {
                    root.resetPositionClock(sample, now);
                    if (LyricsService.isWholeSecondSample(sample)) {
                        root.calibrationBaseSampleMs = sample;
                    } else {
                        root.positionIsQuantized = false;
                        root.stopPositionCalibration();
                    }
                }
            } else if (root.lyricsList.length === 0) {
                root.updatePositionClock(now, false);
            }
            if (root.lyricsList.length > 0) root.refreshTimeline();
        }
        function onRateChanged() {
            if (!root.cfgEnabled || !root.isPlaying) return;
            const now = Date.now();
            const projected = root.projectPositionAt(now);
            root.positionAnchorMs = projected;
            root.positionAnchorTime = now;
            root.positionPlaybackRate = Math.max(0.1, Number(root.player?.rate || 1));
            root.currentTrackPositionMs = projected;
            root.startPositionCalibration(now);
            root.player?.updatePosition();
            root.refreshTimeline();
        }
    }

    onActiveLineIndexChanged: scheduleTimelineWake()
    onActiveLineHasPartsChanged: scheduleTimelineWake()
    onLyricsListChanged: {
        const prefixMax = new Array(lyricsList ? lyricsList.length : 0);
        let maxEnd = 0;
        for (let i = 0; i < prefixMax.length; i++) {
            prefixMax[i] = maxEnd;
            const end = (lyricsList[i].startTimeMs || 0) + (lyricsList[i].durationMs || 0);
            if (end > maxEnd) maxEnd = end;
        }
        lyricsMaxPrevEndMs = prefixMax;
        refreshTimeline();
    }
    onExpandedChanged: {
        if (root.expanded && root.cfgEnabled && root.isPlaying) {
            player?.updatePosition();
            refreshTimeline();
        }
    }

    // Debounce timer to allow MPRIS metadata to fully settle across async DBus events
    Timer {
        id: songDebounceTimer
        interval: 300
        repeat: false
        onTriggered: {
            root.executeSongFetch();
        }
    }

    function triggerSongChange(clearExisting) {
        if (!cfgEnabled) return;
        requestGeneration += 1;
        if (clearExisting) {
            root.lyricsList = [];
            root.activeLineIndex = -1;
            root.isLoadingLyrics = false;
        }
        if (isPlaying) songDebounceTimer.restart();
        else songDebounceTimer.stop();
    }

    onTrackTitleChanged: {
        reanchorForTrack();
        scheduleColorLookup();
        scheduleTrackUrlLookup();
        triggerSongChange(true);
    }
    onTrackArtistChanged: {
        reanchorForTrack();
        scheduleColorLookup();
        scheduleTrackUrlLookup();
        triggerSongChange(true);
    }
    onTrackUrlChanged: triggerSongChange(false)
    onTrackDurationChanged: {
        reanchorForTrack();
        scheduleTrackUrlLookup(false);
        triggerSongChange(false);
    }
    onPlayerChanged: {
        reanchorForTrack();
        scheduleColorLookup();
        scheduleTrackUrlLookup();
        triggerSongChange(true);
    }
    onTrackArtUrlChanged: scheduleColorLookup()
    onCfgUseAlbumColorChanged: scheduleColorLookup()
    onCfgEnabledChanged: {
        requestGeneration += 1;
        sharedLookupActive = false;
        songDebounceTimer.stop();
        lastLoadedTrackKey = "";
        isLoadingLyrics = false;
        pendingBackendPhases = 0;
        if (cfgEnabled) {
            if (isPlaying) {
                reanchorForTrack();
                scheduleTrackUrlLookup();
                scheduleColorLookup();
                triggerSongChange(true);
            }
        } else {
            fastLyricsReader.terminateAll();
            richLyricsReader.terminateAll();
            youtubeLyricsReader.terminateAll();
            browserBridgeReader.terminateAll();
            trackUrlReader.terminateAll();
            sharedColorReader.terminateAll();
            trackUrlLookupGeneration += 1;
            colorLookupGeneration += 1;
            trackUrlRetryTimer.stop();
            colorRetryTimer.stop();
            lyricsList = [];
            activeLineIndex = -1;
            trackUrl = "";
            positionClockInitialized = false;
            positionIsQuantized = false;
            stopPositionCalibration();
            sharedAlbumArtReady = false;
        }
    }
    onIsPlayingChanged: {
        if (!cfgEnabled) return;
        if (isPlaying) {
            reanchorForTrack();
            const key = JSON.stringify([Number(player?.instancePid || 0), trackTitle,
                                        trackArtist, Math.round(trackDuration), trackUrl]);
            if (lyricsList.length === 0 || key !== lastLoadedTrackKey) {
                triggerSongChange(true);
            } else {
                refreshTimeline();
            }
            if (!trackUrl) scheduleTrackUrlLookup();
            if (!sharedAlbumArtReady) scheduleColorLookup();
        } else {
            songDebounceTimer.stop();
            trackUrlLookupGeneration += 1;
            colorLookupGeneration += 1;
            trackUrlRetryTimer.stop();
            colorRetryTimer.stop();
            isLoadingLyrics = false;
            positionClockInitialized = false;
            stopPositionCalibration();
        }
    }

    function executeSongFetch() {
        if (!cfgEnabled || !isPlaying || !trackTitle) {
            lyricsList = [];
            lastLoadedTrackKey = "";
            isLoadingLyrics = false;
            return;
        }

        var key = JSON.stringify([Number(player?.instancePid || 0), trackTitle,
                                  trackArtist, Math.round(trackDuration), trackUrl]);
        if (key === lastLoadedTrackKey && lyricsList.length > 0) return;
        const sameTrackRefinement = lyricsList.length > 0
            && lastFetchedTitle === trackTitle && lastFetchedArtist === trackArtist
            && lastFetchedPlayerPid === Number(player?.instancePid || 0)
            && (lastFetchedUrl === trackUrl || (!lastFetchedUrl && !!trackUrl));
        lastLoadedTrackKey = key;
        lastFetchedTitle = trackTitle;
        lastFetchedArtist = trackArtist;
        lastFetchedUrl = trackUrl;
        lastFetchedPlayerPid = Number(player?.instancePid || 0);
        if (!sameTrackRefinement) {
            lyricsList = [];
            activeLineIndex = -1;
        }
        isLoadingLyrics = true;
        if (!sameTrackRefinement) backendQuality = -1;
        legacyFallbackStarted = false;
        pendingBackendPhases = LyricsService.extractVideoId(trackUrl) ? 4 : 2;
        sharedLookupKey = JSON.stringify([trackTitle, trackArtist, trackAlbum,
                                         Math.round(trackDuration),
                                         LyricsService.extractVideoId(trackUrl)]);
        sharedCompletedPhases = ({});
        sharedLookupActive = true;
        // Call the shared session service directly over D-Bus (zero client python3 forks).
        const lookupKey = sharedLookupKey;
        const lookupPayload = JSON.stringify({
            key: lookupKey,
            title: trackTitle,
            artist: trackArtist,
            album: trackAlbum,
            duration: Math.max(0, trackDuration),
            video_id: LyricsService.extractVideoId(trackUrl)
        });
        DBus.SessionBus.asyncCall({
            service: "org.kde.plasma.BetterLyrics.Control",
            path: "/org/kde/plasma/BetterLyrics/Control",
            iface: "org.kde.plasma.BetterLyrics.Control",
            member: "Lookup",
            arguments: [lookupPayload]
        }, function(reply) {
            if (!root.sharedLookupActive || lookupKey !== root.sharedLookupKey) return;
            try {
                const response = JSON.parse(root.unwrapDbusString(reply).trim());
                if (response.key !== lookupKey || !Array.isArray(response.results)
                        || response.expected !== root.pendingBackendPhases +
                            Object.keys(root.sharedCompletedPhases).length)
                    throw new Error("Invalid shared lookup response");
                for (const payload of response.results) root.sharedPhaseResult(lookupKey, payload);
            } catch (error) {
                sharedLyricsReader.run(sharedLookupCommand(lookupKey));
            }
        }, function() {
            if (!root.sharedLookupActive || lookupKey !== root.sharedLookupKey) return;
            sharedLyricsReader.run(sharedLookupCommand(lookupKey));
        });
    }

    function updateActiveLine() {
        if (!lyricsList || lyricsList.length === 0) {
            activeLineIndex = -1;
            return;
        }
        var pos = adjustedPositionMs;
        if (pos < lyricsList[0].startTimeMs) {
            activeLineIndex = 0;
            return;
        }
        // O(1) fast path: during steady 30Hz karaoke ticks, pos almost always
        // remains within the current active line's [start, end) window and past
        // every earlier line's end time.
        if (activeLineIndex >= 0 && activeLineIndex < lyricsList.length) {
            var cur = lyricsList[activeLineIndex];
            var curStart = cur.startTimeMs;
            var curEnd = curStart + cur.durationMs;
            if (pos >= curStart && pos < curEnd
                    && (activeLineIndex === 0 || pos >= (lyricsMaxPrevEndMs[activeLineIndex] || 0))) {
                return;
            }
        }
        var found = 0;

        for (var i = 0; i < lyricsList.length; i++) {
            var line = lyricsList[i];
            var start = line.startTimeMs;
            var end = start + line.durationMs;
            if (pos >= start && pos < end) {
                found = i;
                break;
            } else if (pos >= start) {
                found = i;
            }
        }
        if (found !== activeLineIndex) {
            activeLineIndex = found;
        }
    }

    function handleLineClick(timeMs) {
        if (root.player && root.player.canSeek && root.lyricsList.length > 0 && !root.lyricsList[0].isUnsynced
                && Number.isFinite(timeMs) && timeMs >= 0) {
            root.player.position = timeMs * 1000;
            resetPositionClock(timeMs, Date.now());
            refreshTimeline();
        }
    }

    onCfgTimingOffsetMsChanged: refreshTimeline()

    function retryLyrics() {
        if (!cfgEnabled || !isPlaying) return;
        triggerSongChange(true);
    }

    compactRepresentation: PanelCompactRepresentation {
        horizontal: Plasmoid.formFactor === PlasmaCore.Types.Horizontal
        serviceEnabled: root.cfgEnabled
        playing: root.isPlaying
        loading: root.isLoadingLyrics
        activeLine: root.activeLineIndex >= 0 && root.activeLineIndex < root.lyricsList.length
                    ? root.lyricsList[root.activeLineIndex] : null
        previousLine: {
            for (let i = root.activeLineIndex - 1; i >= 0; i--) {
                const candidate = root.lyricsList[i];
                if (!candidate.isInstrumental && !candidate.isUnsynced
                        && (candidate.words || "").trim()) return candidate;
            }
            return null;
        }
        nextLine: root.activeLineIndex >= 0 && root.activeLineIndex + 1 < root.lyricsList.length
                  ? root.lyricsList[root.activeLineIndex + 1] : null
        title: root.trackTitle
        artist: root.trackArtist
        romanizationPrimary: root.cfgEnableRomanization && root.cfgRomanizationPrimary
        preferredWidth: Plasmoid.configuration.panelWidth || 280
        onActivated: root.expanded = !root.expanded
    }

    fullRepresentation: Component {
        Item {
            Layout.minimumWidth: root.inPanel ? 280 : 200
            Layout.minimumHeight: root.inPanel ? 220 : 40
            Layout.preferredWidth: root.inPanel ? 480 : 400
            Layout.preferredHeight: root.inPanel ? 420 : 100

            PanelPopup {
                anchors.fill: parent
                visible: root.inPanel
                serviceEnabled: root.cfgEnabled
                playing: root.isPlaying
                loading: root.isLoadingLyrics
                lyricsList: root.lyricsList
                activeLineIndex: root.activeLineIndex
                positionMs: root.adjustedPositionMs
                title: root.trackTitle
                artist: root.trackArtist
                sourceName: root.lyricsSource
                syncType: root.lyricsSyncType
                lyricColor: Kirigami.Theme.textColor
                fontFamily: root.cfgFontFamily
                fontSize: Math.min(28, root.cfgFontSize)
                fontBold: root.cfgFontBold
                fontItalic: root.cfgFontItalic
                romanizationEnabled: root.cfgEnableRomanization
                romanizationPrimary: root.cfgRomanizationPrimary
                romanizationOpacity: root.cfgRomanizationOpacity
                showBothScripts: root.cfgShowBothScripts
                onRetryRequested: root.retryLyrics()
                onStartRequested: root.setEnabledForThisMode(true)
                onSeekRequested: function(timeMs) { root.handleLineClick(timeMs); }
            }

            // Keep the desktop presentation in the full representation.
            Item {
                id: contentContainer
                anchors.fill: parent
                visible: !root.inPanel && opacity > 0.001
                opacity: root.inPanel ? 0 : (root.shouldBeVisible ? 1.0 : 0.0)

                Behavior on opacity {
                    NumberAnimation { duration: 250; easing.type: Easing.InOutQuad }
                }

                Loader {
                    anchors.fill: parent
                    active: !root.inPanel && root.lyricsList.length > 0
                    sourceComponent: root.height < 220 ? steppedViewComponent : streamViewComponent
                }
            }
        }
    }

    Component {
        id: steppedViewComponent
        SteppedLyricsView {
            lyricsList: root.lyricsList
            activeLineIndex: root.activeLineIndex
            playbackActive: root.isPlaying
            currentPositionMs: root.adjustedPositionMs
            activeColor: root.activeLyricColor
            inactiveColor: root.inactiveLyricColor
            fontFamily: root.cfgFontFamily
            fontSize: root.cfgFontSize
            fontBold: root.cfgFontBold
            fontItalic: root.cfgFontItalic
            enableWobble: root.cfgEnableWobble
            enableShadow: root.cfgEnableShadow
            enableRomanization: root.cfgEnableRomanization
            romanizationOpacity: root.cfgRomanizationOpacity
            romanizationPrimary: root.cfgRomanizationPrimary
            showBothScripts: root.cfgShowBothScripts
            onLineClicked: function(timeMs) { root.handleLineClick(timeMs); }
        }
    }

    Component {
        id: streamViewComponent
        LyricsStreamView {
            lyricsList: root.lyricsList
            activeLineIndex: root.activeLineIndex
            playbackActive: root.isPlaying
            currentPositionMs: root.adjustedPositionMs
            activeColor: root.activeLyricColor
            inactiveColor: root.inactiveLyricColor
            fontFamily: root.cfgFontFamily
            fontSize: root.cfgFontSize
            fontBold: root.cfgFontBold
            fontItalic: root.cfgFontItalic
            enableWobble: root.cfgEnableWobble
            enableShadow: root.cfgEnableShadow
            enableRomanization: root.cfgEnableRomanization
            romanizationOpacity: root.cfgRomanizationOpacity
            romanizationPrimary: root.cfgRomanizationPrimary
            showBothScripts: root.cfgShowBothScripts
            onLineClicked: function(timeMs) { root.handleLineClick(timeMs); }
        }
    }

    Component.onCompleted: {
        if (cfgFollowsGlobal) refreshGlobalEnabled();
        if ((Plasmoid.configuration.timingOffsetSemanticsVersion || 0) < 1) {
            // Versions through 1.1.0 added the setting to playback position,
            // so negative meant later. Preserve the actual timing while
            // adopting the extension's positive-means-later convention.
            const legacyOffset = Plasmoid.configuration.timingOffsetMs !== undefined
                               ? Plasmoid.configuration.timingOffsetMs : -150;
            Plasmoid.configuration.timingOffsetMs = -legacyOffset;
            Plasmoid.configuration.timingOffsetSemanticsVersion = 1;
        }
        if (cfgEnabled && isPlaying) {
            scheduleTrackUrlLookup();
            scheduleColorLookup();
        }
        if (cfgEnabled) triggerSongChange(true);
    }
}
