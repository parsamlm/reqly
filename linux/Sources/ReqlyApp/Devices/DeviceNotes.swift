extension AppModel {
    /// The devices' status note, " · Devices can connect", while Reqly captures and devices on the
    /// network may send their traffic through it: see ``DeviceNotes``.
    var devicesNotes: [StatusNote] { DeviceNotes.notes(isCapturing: isCapturing, devices: devices) }
}
