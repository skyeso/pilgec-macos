import Foundation
import IOKit
import IOKit.ps

/// Alt süreç (ioreg/pmset) başlatmadan doğrudan çekirdek IOKit kayıtlarından (~35 µs) pil ve güç verilerini okur.
public final class BatteryReader {
    private var batteryService: io_service_t = IO_OBJECT_NULL
    private var packService: io_registry_entry_t = IO_OBJECT_NULL
    private let smc = SMCReader()

    public init() {
        openServicesIfNeeded()
    }

    deinit {
        closeServices()
    }

    /// IOKit CFNumber 64-bit işaretli tam sayı dönüşümü (UInt64 bit-pattern olarak saklanan negatif mA/mW değerlerini korur).
    public static func signedInt64(_ any: Any?) -> Int64? {
        guard let num = any as? NSNumber else { return nil }
        let cType = String(cString: num.objCType)
        if cType == "Q" {
            return Int64(bitPattern: num.uint64Value)
        }
        return num.int64Value
    }

    private func openServicesIfNeeded() {
        if batteryService == IO_OBJECT_NULL {
            batteryService = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        }
        if batteryService != IO_OBJECT_NULL && packService == IO_OBJECT_NULL {
            packService = Self.findChildEntry(parent: batteryService, conformingTo: "AppleSmartBatteryPack")
        }
    }

    private func closeServices() {
        if packService != IO_OBJECT_NULL {
            IOObjectRelease(packService)
            packService = IO_OBJECT_NULL
        }
        if batteryService != IO_OBJECT_NULL {
            IOObjectRelease(batteryService)
            batteryService = IO_OBJECT_NULL
        }
    }

    private static func findChildEntry(parent: io_registry_entry_t, conformingTo className: String) -> io_registry_entry_t {
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IORegistryEntryGetChildIterator(parent, kIOServicePlane, &iterator) == KERN_SUCCESS else {
            return IO_OBJECT_NULL
        }
        defer { IOObjectRelease(iterator) }

        var child = IOIteratorNext(iterator)
        while child != IO_OBJECT_NULL {
            if IOObjectConformsTo(child, className) != 0 {
                return child
            }
            IOObjectRelease(child)
            child = IOIteratorNext(iterator)
        }
        return IO_OBJECT_NULL
    }

    private static func readProperties(of entry: io_registry_entry_t) -> [String: Any]? {
        guard entry != IO_OBJECT_NULL else { return nil }
        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(entry, &unmanagedProps, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS, let cfDict = unmanagedProps?.takeRetainedValue() else {
            return nil
        }
        return cfDict as NSDictionary as? [String: Any]
    }

    public func readSnapshot() -> BatterySnapshot {
        openServicesIfNeeded()

        guard let props = Self.readProperties(of: batteryService) else {
            return BatterySnapshot(isInstalled: false)
        }

        let isInstalled = (props["BatteryInstalled"] as? Bool) ?? true
        let rawExternal = (props["ExternalConnected"] as? Bool) ?? (props["AppleRawExternalConnected"] as? Bool) ?? false
        let rawIsCharging = (props["IsCharging"] as? Bool) ?? false
        let fullyCharged = (props["FullyCharged"] as? Bool) ?? false

        // 1) macOS standart güç kaynağı yüzdesi ve süre tahmini (IOPowerSources)
        var uiPercentage = (props["CurrentCapacity"] as? Int) ?? 0
        var psIsCharging: Bool?
        var psExternal: Bool?
        var psMinutesRemaining: Int?

        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for item in list {
                guard let desc = IOPSGetPowerSourceDescription(blob, item)?.takeUnretainedValue() as? [String: Any] else {
                    continue
                }
                if let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
                   let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int, maxCap > 0 {
                    uiPercentage = Int(round((Double(cur) / Double(maxCap)) * 100.0))
                }
                if let charging = desc[kIOPSIsChargingKey as String] as? Bool {
                    psIsCharging = charging
                }
                if let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                    psExternal = (state == kIOPSACPowerValue)
                }
                if (psIsCharging ?? rawIsCharging) {
                    if let tFull = desc[kIOPSTimeToFullChargeKey as String] as? Int, tFull > 0, tFull < 6000 {
                        psMinutesRemaining = tFull
                    }
                } else {
                    if let tEmpty = desc[kIOPSTimeToEmptyKey as String] as? Int, tEmpty > 0, tEmpty < 6000 {
                        psMinutesRemaining = tEmpty
                    }
                }
                break
            }
        }

        let externalConnected = psExternal ?? rawExternal
        let isCharging = psIsCharging ?? rawIsCharging

        // Yedek süre tahmini (AppleSmartBattery)
        if psMinutesRemaining == nil {
            if isCharging, let avgFull = props["AvgTimeToFull"] as? Int, avgFull > 0, avgFull < 6000 {
                psMinutesRemaining = avgFull
            } else if !externalConnected, let avgEmpty = props["AvgTimeToEmpty"] as? Int, avgEmpty > 0, avgEmpty < 6000 {
                psMinutesRemaining = avgEmpty
            } else if let tr = props["TimeRemaining"] as? Int, tr > 0, tr < 6000 {
                psMinutesRemaining = tr
            }
        }

        // 2) Pil voltajı ve akımı
        let batteryData = props["BatteryData"] as? [String: Any]
        let voltageMV = Self.signedInt64(props["AppleRawBatteryVoltage"])
            ?? Self.signedInt64(props["Voltage"])
            ?? Self.signedInt64(batteryData?["Voltage"])
            ?? 0
        let amperageMA = Self.signedInt64(props["InstantAmperage"])
            ?? Self.signedInt64(props["Amperage"])
            ?? Self.signedInt64(batteryData?["InstantAmperage"])
            ?? 0

        let batteryVoltageV = Double(max(0, voltageMV)) / 1000.0
        var batteryAmperageA = Double(amperageMA) / 1000.0
        let computedBatteryWatts = (Double(voltageMV) * Double(amperageMA)) / 1_000_000.0

        // 3) AppleSMC anlık sensörleri (`PSTR`, `PDTR`, `VD0R`, `ID0R`) + AppleSmartBattery PowerTelemetryData yedeği
        let smcSysWatts = smc.readDouble(.systemTotalWatts).flatMap { ($0 > 0.05 && $0 < 300.0) ? $0 : nil }
        let smcAdapterWatts = smc.readDouble(.adapterInputWatts).flatMap { ($0 > 0.05 && $0 < 300.0) ? $0 : nil }
        let smcAdapterVolts = smc.readDouble(.adapterVoltage).flatMap { ($0 > 0.5 && $0 < 60.0) ? $0 : nil }
        let smcAdapterAmps = smc.readDouble(.adapterCurrent).flatMap { ($0 >= 0.01 && $0 < 20.0) ? $0 : nil }

        let telemetry = props["PowerTelemetryData"] as? [String: Any]
        let rawSysPowerInMW = Self.signedInt64(telemetry?["SystemPowerIn"]) ?? 0
        let rawSysLoadMW = Self.signedInt64(telemetry?["SystemLoad"]) ?? 0
        let rawTelemetryBattMW = Self.signedInt64(telemetry?["BatteryPower"])
        let rawSysVoltInMV = Self.signedInt64(telemetry?["SystemVoltageIn"]) ?? 0
        let rawSysCurrInMA = Self.signedInt64(telemetry?["SystemCurrentIn"]) ?? 0

        // AppleSmartBattery yedek pil net güç akışı (+ şarj, - deşarj)
        var smartBatteryFlowWatts = computedBatteryWatts
        if let tBattMW = rawTelemetryBattMW, abs(tBattMW) < 260_000, tBattMW != 0 {
            let tWatts = Double(tBattMW) / 1000.0
            if amperageMA < 0 && tWatts > 0 {
                smartBatteryFlowWatts = -tWatts
            } else {
                smartBatteryFlowWatts = tWatts
            }
        }
        if !isCharging && externalConnected && abs(amperageMA) < 15 && abs(smartBatteryFlowWatts) < 1.5 {
            smartBatteryFlowWatts = 0.0
        }

        // Adaptör giriş gücü, Mac sistem yükü ve tutarlı pil akışı
        let adapterInputWatts: Double
        let adapterVoltageV: Double
        let adapterCurrentA: Double
        let systemLoadWatts: Double
        var batteryFlowWatts: Double

        if externalConnected {
            if let smcIn = smcAdapterWatts {
                adapterInputWatts = smcIn
            } else if let v = smcAdapterVolts, let a = smcAdapterAmps, (v * a) > 0.05, (v * a) < 300.0 {
                adapterInputWatts = v * a
            } else if rawSysPowerInMW > 0 && rawSysPowerInMW < 300_000 {
                adapterInputWatts = Double(rawSysPowerInMW) / 1000.0
            } else {
                let fallbackSys = smcSysWatts ?? (rawSysLoadMW > 0 && rawSysLoadMW < 250_000 ? Double(rawSysLoadMW) / 1000.0 : 0.0)
                adapterInputWatts = max(0.0, fallbackSys + max(0.0, smartBatteryFlowWatts))
            }

            adapterVoltageV = smcAdapterVolts ?? (rawSysVoltInMV > 0 ? Double(rawSysVoltInMV) / 1000.0 : 0.0)
            if let smcAmps = smcAdapterAmps {
                adapterCurrentA = smcAmps
            } else if rawSysCurrInMA > 0 {
                adapterCurrentA = Double(rawSysCurrInMA) / 1000.0
            } else if adapterVoltageV > 0.5 && adapterInputWatts > 0.05 {
                adapterCurrentA = adapterInputWatts / adapterVoltageV
            } else {
                adapterCurrentA = 0.0
            }

            if let smcSys = smcSysWatts {
                systemLoadWatts = smcSys
            } else if rawSysLoadMW > 0 && rawSysLoadMW < 260_000 {
                systemLoadWatts = Double(rawSysLoadMW) / 1000.0
            } else {
                systemLoadWatts = max(0.0, adapterInputWatts - max(0.0, smartBatteryFlowWatts))
            }

            // SMC hem adaptör hem sistem gücünü anlık veriyorsa pil akışını da 30 sn gecikmesiz tutarlı hesapla
            if let smcIn = smcAdapterWatts, let smcSys = smcSysWatts, smcIn >= 1.0 {
                let netFlow = smcIn - smcSys
                if (fullyCharged || !isCharging) && abs(netFlow) < 1.5 && abs(amperageMA) < 50 {
                    batteryFlowWatts = 0.0
                } else {
                    batteryFlowWatts = netFlow
                }
                // Doğrudan okunan pozitif akımı, düşük bir SMC farkıyla silme.
                if batteryVoltageV > 1.0 && amperageMA < 150 {
                    batteryAmperageA = batteryFlowWatts / batteryVoltageV
                }
            } else {
                batteryFlowWatts = smartBatteryFlowWatts
            }
        } else {
            adapterInputWatts = 0.0
            adapterVoltageV = 0.0
            adapterCurrentA = 0.0

            if let smcSys = smcSysWatts {
                systemLoadWatts = smcSys
                batteryFlowWatts = -smcSys
                if batteryVoltageV > 1.0 {
                    batteryAmperageA = batteryFlowWatts / batteryVoltageV
                }
            } else {
                batteryFlowWatts = smartBatteryFlowWatts <= 0 ? smartBatteryFlowWatts : -abs(smartBatteryFlowWatts)
                if rawSysLoadMW > 0 && rawSysLoadMW < 260_000 {
                    systemLoadWatts = Double(rawSysLoadMW) / 1000.0
                } else {
                    systemLoadWatts = abs(batteryFlowWatts)
                }
            }
        }

        // 4) Kapasite ve döngü bilgileri (üst seviye + BatteryData + AppleSmartBatteryPack yedekli)
        let packProps = Self.readProperties(of: packService)
        let packBatteryData = packProps?["BatteryData"] as? [String: Any]

        let currentMAH = Int(Self.signedInt64(props["AppleRawCurrentCapacity"])
            ?? Self.signedInt64(batteryData?["AppleRawCurrentCapacity"])
            ?? Self.signedInt64(packBatteryData?["AppleRawCurrentCapacity"]) ?? 0)
        let maxMAH = Int(Self.signedInt64(props["AppleRawMaxCapacity"])
            ?? Self.signedInt64(batteryData?["AppleRawMaxCapacity"])
            ?? Self.signedInt64(packBatteryData?["AppleRawMaxCapacity"]) ?? 0)
        let designMAH = Int(Self.signedInt64(props["DesignCapacity"])
            ?? Self.signedInt64(batteryData?["DesignCapacity"])
            ?? Self.signedInt64(packBatteryData?["DesignCapacity"]) ?? 0)
        let nominalMAH = Int(Self.signedInt64(props["NominalChargeCapacity"])
            ?? Self.signedInt64(batteryData?["NominalChargeCapacity"])
            ?? Self.signedInt64(packBatteryData?["NominalChargeCapacity"]) ?? 0)
        let cycleCount = Int(Self.signedInt64(props["CycleCount"])
            ?? Self.signedInt64(packBatteryData?["CycleCount"]) ?? 0)
        let designCycles = Int(Self.signedInt64(props["DesignCycleCount9C"]) ?? 1000)

        // 5) Pil sıcaklığı (centi-Celsius: örn. 2939 -> 29.39 °C)
        let rawTemp = Self.signedInt64(props["Temperature"])
            ?? Self.signedInt64(batteryData?["Temperature"])
            ?? Self.signedInt64(packBatteryData?["Temperature"])
            ?? Self.signedInt64(packBatteryData?["VirtualTemperature"])

        var temperatureC: Double?
        if let rt = rawTemp, rt > 0, rt < 10_000 {
            temperatureC = Double(rt) / 100.0
        }

        var minTempC: Double?
        var avgTempC: Double?
        var maxTempC: Double?
        if let lifetime = (packBatteryData?["LifetimeData"] as? [String: Any]) ?? (props["LifetimeData"] as? [String: Any]) {
            if let minT = Self.signedInt64(lifetime["MinimumTemperature"]), minT > -40, minT < 100 {
                minTempC = Double(minT)
            }
            if let maxT = Self.signedInt64(lifetime["MaximumTemperature"]), maxT > 0, maxT < 120 {
                maxTempC = Double(maxT)
            }
            if let avgT = Self.signedInt64(lifetime["AverageTemperature"]), avgT > 0 {
                avgTempC = avgT > 100 ? Double(avgT) / 10.0 : Double(avgT)
            }
        }

        // 6) Adaptör detayları
        let adapterDetails = (props["AdapterDetails"] as? [String: Any])
            ?? ((props["AppleRawAdapterDetails"] as? [[String: Any]])?.first)
        let adapterName = (adapterDetails?["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let adapterMfg = (adapterDetails?["Manufacturer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let adapterWatts = adapterDetails?["Watts"] as? Int
        let negotiatedMV = Self.signedInt64(adapterDetails?["AdapterVoltage"])
        let negotiatedMA = Self.signedInt64(adapterDetails?["Current"])

        return BatterySnapshot(
            timestamp: Date().timeIntervalSince1970,
            isInstalled: isInstalled,
            percentage: max(0, min(100, uiPercentage)),
            externalConnected: externalConnected,
            isCharging: isCharging,
            isFullyCharged: fullyCharged,
            adapterInputWatts: adapterInputWatts,
            batteryFlowWatts: batteryFlowWatts,
            systemLoadWatts: systemLoadWatts,
            batteryVoltageV: batteryVoltageV,
            batteryAmperageA: batteryAmperageA,
            adapterVoltageV: adapterVoltageV,
            adapterCurrentA: adapterCurrentA,
            currentCapacityMAH: currentMAH,
            maxCapacityMAH: maxMAH,
            designCapacityMAH: designMAH,
            nominalCapacityMAH: nominalMAH,
            cycleCount: cycleCount,
            designCycleCount: designCycles > 0 ? designCycles : 1000,
            temperatureC: temperatureC,
            minTemperatureC: minTempC,
            avgTemperatureC: avgTempC,
            maxTemperatureC: maxTempC,
            minutesRemaining: psMinutesRemaining,
            adapterName: (adapterName?.isEmpty == false) ? adapterName : nil,
            adapterManufacturer: (adapterMfg?.isEmpty == false) ? adapterMfg : nil,
            adapterRatedWatts: (adapterWatts ?? 0) > 0 ? adapterWatts : nil,
            adapterNegotiatedVolts: (negotiatedMV ?? 0) > 0 ? Double(negotiatedMV!) / 1000.0 : nil,
            adapterNegotiatedAmps: (negotiatedMA ?? 0) > 0 ? Double(negotiatedMA!) / 1000.0 : nil
        )
    }

    public var serviceHandle: io_service_t {
        openServicesIfNeeded()
        return batteryService
    }
}
