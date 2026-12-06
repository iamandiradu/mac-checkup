import Foundation

/// Captured `system_profiler -json` output (serial numbers, addresses and names replaced by fake values).
enum Fixtures {
    static func data(_ s: String) -> Data { Data(s.utf8) }

    static let hardware = """
    { "SPHardwareDataType" : [ {
      "_name" : "hardware_overview",
      "activation_lock_status" : "activation_lock_disabled",
      "boot_rom_version" : "20457.41.3",
      "chip_type" : "Apple M4 Pro",
      "machine_model" : "Mac16,8",
      "machine_name" : "MacBook Pro",
      "model_number" : "MX2H3XX/A",
      "number_processors" : "proc 12:0:8:4",
      "os_loader_version" : "20457.41.3",
      "physical_memory" : "24 GB",
      "platform_UUID" : "00000000-1111-2222-3333-444455556666",
      "provisioning_UDID" : "00006040-000000000000801C",
      "serial_number" : "FAKESER123"
    } ] }
    """

    static let memory = """
    { "SPMemoryDataType" : [ { "dimm_manufacturer" : "Micron", "dimm_type" : "LPDDR5", "SPMemoryDataType" : "24 GB" } ] }
    """

    static let displays = """
    { "SPDisplaysDataType" : [ {
      "_name" : "Apple M4 Pro",
      "spdisplays_mtlgpufamilysupport" : "spdisplays_metal4",
      "spdisplays_ndrvs" : [ {
          "_name" : "Color LCD",
          "_spdisplays_display-serial-number" : "fd000001",
          "_spdisplays_pixels" : "3600 x 2338",
          "_spdisplays_resolution" : "1800 x 1169 @ 120.00Hz",
          "spdisplays_connection_type" : "spdisplays_internal",
          "spdisplays_display_type" : "spdisplays_built-in-liquid-retina-xdr",
          "spdisplays_main" : "spdisplays_yes"
        }, {
          "_name" : "DELL U2723QE",
          "_spdisplays_resolution" : "2560 x 1440 @ 60.00Hz",
          "spdisplays_connection_type" : "spdisplays_displayport"
        } ],
      "spdisplays_vendor" : "sppci_vendor_Apple",
      "sppci_bus" : "spdisplays_builtin",
      "sppci_cores" : "16",
      "sppci_device_type" : "spdisplays_gpu",
      "sppci_model" : "Apple M4 Pro"
    } ] }
    """

    static let storage = """
    { "SPStorageDataType" : [
      { "_name" : "Macintosh HD - Data", "bsd_name" : "disk3s5", "file_system" : "APFS", "free_space_in_bytes" : 161733976064,
        "mount_point" : "/System/Volumes/Data",
        "physical_drive" : { "device_name" : "APPLE SSD AP0512Z", "is_internal_disk" : "yes", "medium_type" : "ssd", "protocol" : "Apple Fabric", "smart_status" : "Verified" },
        "size_in_bytes" : 494384795648, "writable" : "yes" },
      { "_name" : "iOS Simulator", "bsd_name" : "disk9s1", "file_system" : "APFS", "free_space_in_bytes" : 514469888,
        "mount_point" : "/private/var/run/com.apple.security.cryptexd/mnt/x",
        "physical_drive" : { "device_name" : "Disk Image", "is_internal_disk" : "no", "protocol" : "Disk Image" },
        "size_in_bytes" : 19096666112, "writable" : "no" },
      { "_name" : "Macintosh HD", "bsd_name" : "disk3s1s1", "file_system" : "APFS", "free_space_in_bytes" : 161722429440,
        "mount_point" : "/",
        "physical_drive" : { "device_name" : "APPLE SSD AP0512Z", "is_internal_disk" : "yes", "medium_type" : "ssd", "protocol" : "Apple Fabric", "smart_status" : "Verified" },
        "size_in_bytes" : 494384795648, "writable" : "no" },
      { "_name" : "Backup", "bsd_name" : "disk5s2", "file_system" : "APFS", "free_space_in_bytes" : 10000000000,
        "mount_point" : "/Volumes/Backup",
        "physical_drive" : { "device_name" : "Samsung T7", "is_internal_disk" : "no", "protocol" : "USB" },
        "size_in_bytes" : 1000000000000, "writable" : "yes" },
      { "_name" : "Installer", "bsd_name" : "disk4s1", "file_system" : "HFS+", "free_space_in_bytes" : 3276800,
        "mount_point" : "/Volumes/Installer",
        "physical_drive" : { "device_name" : "Disk Image", "is_internal_disk" : "no", "protocol" : "Disk Image" },
        "size_in_bytes" : 33787904, "writable" : "no" }
    ] }
    """

    static let nvme = """
    { "SPNVMeDataType" : [ { "_items" : [ {
          "_name" : "APPLE SSD AP0512Z", "bsd_name" : "disk0", "detachable_drive" : "no", "device_model" : "APPLE SSD AP0512Z",
          "device_revision" : "241.40.4", "device_serial" : "fakeserial0001", "removable_media" : "no",
          "size" : "500,28 GB", "size_in_bytes" : 500277792768, "smart_status" : "Verified", "spnvme_trim_support" : "Yes"
        } ], "_name" : "Apple SSD Controller" } ] }
    """

    static let usbLegacy = """
    { "SPUSBDataType" : [ { "_name" : "USB31Bus", "_items" : [
        { "_name" : "USB Receiver", "manufacturer" : "Logitech", "device_speed" : "full_speed", "serial_num" : "LOGI000001",
          "_items" : [ { "_name" : "Hub Child", "manufacturer" : "Acme" } ] }
    ] } ] }
    """

    static let usbHost = """
    { "SPUSBHostDataType" : [
      { "_name" : "USB 3.1 Bus", "Driver" : "AppleT8132USBXHCI", "USBKeyHardwareType" : "Built-in",
        "_items" : [ { "_name" : "Extreme SSD", "USBDeviceKeyVendorName" : "SanDisk", "USBDeviceKeyLinkSpeed" : "10 Gb/s", "USBDeviceKeySerialNumber" : "SANDISK0001" } ] },
      { "_name" : "USB 3.1 Bus", "Driver" : "AppleT8132USBXHCI" }
    ] }
    """

    static let usbEmpty = """
    { "SPUSBDataType" : [ ] }
    """

    static let thunderbolt = """
    { "SPThunderboltDataType" : [
      { "_name" : "thunderboltusb4_bus_1", "device_name_key" : "MacBook Pro", "vendor_name_key" : "Apple Inc.",
        "receptacle_1_tag" : { "current_speed_key" : "Up to 120 Gb/s", "receptacle_id_key" : "2", "receptacle_status_key" : "receptacle_connected" },
        "_items" : [ { "_name" : "dock", "device_name_key" : "TS4 Dock", "vendor_name_key" : "CalDigit", "mode_key" : "Thunderbolt 4", "switch_uid_key" : "0xFAKE000001" } ] },
      { "_name" : "thunderboltusb4_bus_0", "device_name_key" : "MacBook Pro", "vendor_name_key" : "Apple Inc.",
        "receptacle_1_tag" : { "current_speed_key" : "Up to 120 Gb/s", "receptacle_id_key" : "1", "receptacle_status_key" : "receptacle_no_devices_connected" } }
    ] }
    """

    static let bluetooth = """
    { "SPBluetoothDataType" : [ {
      "controller_properties" : { "controller_address" : "84:2F:00:00:00:01", "controller_chipset" : "BCM_4388C2",
        "controller_firmwareVersion" : "24.2.241.1924", "controller_state" : "attrib_on", "controller_transport" : "PCIe" },
      "device_connected" : [ { "Magic Keyboard" : { "device_address" : "AA:BB:CC:00:00:01", "device_minorType" : "Keyboard", "device_batteryLevelMain" : "81%" } } ],
      "device_not_connected" : [
        { "MX Master" : { "device_address" : "E8:C6:00:00:00:02", "device_minorType" : "Mouse" } },
        { "Jane’s Pods" : { "device_address" : "AC:1D:00:00:00:03", "device_minorType" : "Headphones", "device_serialNumber" : "PODSFAKE0001" } }
      ]
    } ] }
    """

    static let audio = """
    { "SPAudioDataType" : [ { "_name" : "coreaudio_device", "_items" : [
      { "_name" : "MacBook Pro Microphone", "coreaudio_default_audio_input_device" : "spaudio_yes", "coreaudio_device_input" : 1,
        "coreaudio_device_manufacturer" : "Apple Inc.", "coreaudio_device_srate" : 48000, "coreaudio_device_transport" : "coreaudio_device_type_builtin" },
      { "_name" : "MacBook Pro Speakers", "coreaudio_default_audio_output_device" : "spaudio_yes", "coreaudio_device_output" : 2,
        "coreaudio_device_manufacturer" : "Apple Inc.", "coreaudio_device_srate" : 48000, "coreaudio_device_transport" : "coreaudio_device_type_builtin" }
    ] } ] }
    """

    static let camera = """
    { "SPCameraDataType" : [ { "_name" : "MacBook Pro Camera", "spcamera_model-id" : "MacBook Pro Camera", "spcamera_unique-id" : "FAKE-CAMERA-ID-0001" } ] }
    """

    static let power = """
    { "SPPowerDataType" : [
      { "_name" : "spbattery_information",
        "sppower_battery_charge_info" : { "sppower_battery_fully_charged" : "FALSE", "sppower_battery_is_charging" : "TRUE", "sppower_battery_state_of_charge" : 98 },
        "sppower_battery_health_info" : { "sppower_battery_cycle_count" : 300, "sppower_battery_health" : "Service Recommended", "sppower_battery_health_maximum_capacity" : "76%" },
        "sppower_battery_model_info" : { "sppower_battery_serial_number" : "BATTFAKE00001" } },
      { "_name" : "sppower_information",
        "AC Power" : { "Current Power Source" : "TRUE", "HighPowerMode" : "No", "LowPowerMode" : "Yes" },
        "Battery Power" : { "HighPowerMode" : "No", "LowPowerMode" : "No" } },
      { "_name" : "sppower_ac_charger_information", "sppower_ac_charger_watts" : "96", "sppower_battery_charger_connected" : "TRUE" }
    ] }
    """

    static let airport = """
    { "SPAirPortDataType" : [ { "spairport_airport_interfaces" : [
      { "_name" : "en0", "spairport_status_information" : "spairport_status_connected",
        "spairport_supported_phymodes" : "802.11 a/b/g/n/ac/ax", "spairport_wireless_card_type" : "spairport_wireless_card_type_wifi (0x14E4, 0x4388)",
        "spairport_wireless_country_code" : "DK", "spairport_wireless_mac_address" : "e2:2c:00:00:00:5f",
        "spairport_current_network_information" : { "_name" : "<redacted>", "spairport_network_channel" : "37 (6GHz, 160MHz)",
          "spairport_network_phymode" : "802.11ax", "spairport_network_rate" : 1200, "spairport_security_mode" : "spairport_security_mode_wpa3_personal",
          "spairport_signal_noise" : "-54 dBm / -95 dBm" } },
      { "_name" : "awdl0" }
    ] } ] }
    """

    static let network = """
    { "SPNetworkDataType" : [
      { "_name" : "Thunderbolt Bridge", "hardware" : "Ethernet", "interface" : "bridge0", "type" : "Ethernet" },
      { "_name" : "Wi-Fi", "hardware" : "AirPort", "interface" : "en0", "type" : "AirPort", "ip_address" : ["192.168.1.20"] },
      { "_name" : "No interface" }
    ] }
    """

    static let software = """
    { "SPSoftwareDataType" : [ { "_name" : "os_overview", "boot_mode" : "normal_boot", "boot_volume" : "Macintosh HD",
      "kernel_version" : "Darwin 27.2.0", "local_host_name" : "Janes-MacBook-Pro", "os_version" : "macOS 27.2.1 (26B131)",
      "secure_vm" : "secure_vm_enabled", "system_integrity" : "integrity_enabled", "user_name" : "Jane Doe (jane)" } ] }
    """

    static let ibridge = """
    { "SPiBridgeDataType" : [ { "ibridge_secure_boot" : "Reduced Security", "ibridge_sb_sip" : "Enabled" } ] }
    """
}
