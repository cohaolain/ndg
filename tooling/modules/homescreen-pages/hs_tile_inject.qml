    // ---- NDG hub entry (RAM-only, injected by payload.sh; vendor file is bind-mounted, /app untouched) ----
    // Only this small block lives in the vendor screen. The pages load from /tmp/.ndg_hs at runtime, so a
    // mistake in them makes the Loader fail (status Error) instead of breaking the Settings grid.
    Rectangle {
        id: ndgHubTile
        z: 150
        x: root.width - 300
        y: 100
        width: 260
        height: 64
        radius: 10
        visible: !root.customizeMode
        color: ndgHubTileMa.pressed ? "#1E3A1E" : "#12361B"
        border.color: "#7CF08A"
        border.width: 2
        Text { anchors.centerIn: parent; color: "#7CF08A"; font.pixelSize: 28; text: "NDG ▶" }
        MouseArea { id: ndgHubTileMa; anchors.fill: parent; onClicked: ndgHubLoader.active = true }
        Connections { target: root; onVisibleChanged: { if (!root.visible) ndgHubLoader.active = false } }
    }
    Loader {
        id: ndgHubLoader
        z: 2000
        anchors.fill: parent
        active: false
        source: "file:///tmp/.ndg_hs/NdgHub.qml"
        onStatusChanged: { if (status === Loader.Error) { console.log("NDG hub: load error"); active = false } }
    }
    Connections {
        target: ndgHubLoader.item
        ignoreUnknownSignals: true
        onCloseRequested: ndgHubLoader.active = false
    }
