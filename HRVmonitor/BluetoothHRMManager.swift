//
//  BluetoothHRMManager.swift
//  SeeBetter
//
//  Bluetooth Heart Rate Monitor Manager for Coospo and other BLE HR devices
//

import Foundation
import CoreBluetooth
import Combine

// HRV trend direction for simplified UI
enum HRVTrend {
    case rising    // Relaxing - HRV increasing
    case falling   // Straining - HRV decreasing
    case neutral   // Steady
}

class BluetoothHRMManager: NSObject, ObservableObject {
    // MARK: - Published Properties
    @Published var isScanning = false
    @Published var isConnected = false
    @Published var connectionStatus: String = "Not Connected"
    @Published var deviceName: String = ""

    // Heart rate data
    @Published var currentHeartRate: Int = 0
    @Published var heartbeatDetected: Bool = false

    // RR-Interval data for HRV
    @Published var latestRRIntervals: [Double] = []  // In milliseconds
    @Published var validRRIntervals: [Double] = []   // All valid intervals for HRV calculation
    @Published var validPeakTimestamps: [Double] = [] // Timestamps for timeline
    @Published var validRelaxationScores: [Double] = [] // Scores for timeline coloring

    // HRV metrics
    @Published var rmssd: Double = 0  // Beat-to-beat HRV (weighted R-R difference)
    @Published var rmssdAverage: Double = 0  // Average RMSSD
    @Published var instantaneousRMSSD: Double = 0  // RMSSD over RR intervals in last 3 seconds — fast/noisy
    @Published var smoothedRMSSD: Double = 0  // Moving average of instantaneous over last 10 seconds
    @Published var rmssdTrend: HRVTrend = .neutral  // Rising/falling/neutral
    @Published var relaxationScore: Double = -1  // 0-100 relaxation score
    @Published var isCalibrating: Bool = false

    // RMSSD history for smoothing and trend detection
    private var rmssdWithTimestamps: [(value: Double, timestamp: Double)] = []

    // Measurement timing
    @Published var measurementTime: Double = 0
    @Published var measurementStartTime: Date?
    @Published var rrCumulativeTime: Double = 0  // Cumulative time from RR intervals for timeline

    // Available devices
    @Published var discoveredDevices: [CBPeripheral] = []

    // MARK: - Private Properties
    private var centralManager: CBCentralManager!
    private var connectedPeripheral: CBPeripheral?
    private var heartRateCharacteristic: CBCharacteristic?

    // BLE UUIDs for Heart Rate Service
    private let heartRateServiceUUID = CBUUID(string: "180D")
    private let heartRateMeasurementUUID = CBUUID(string: "2A37")
    private let bodySensorLocationUUID = CBUUID(string: "2A38")

    // HRV calculation
    private var rrDifferences: [Double] = []
    private var baselineRRVariability: Double = 0.0
    private var calibrationIntervals: [Double] = []
    private var rmssdHistory: [Double] = []
    private var measurementTimer: Timer?

    // Track cumulative time from RR intervals for accurate timestamps
    private var cumulativeRRTime: Double = 0.0
    private var lastRRInterval: Double = 0.0

    // MARK: - Initialization
    override init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: nil)
    }

    // MARK: - Public Methods
    func startScanning() {
        guard centralManager.state == .poweredOn else {
            connectionStatus = "Bluetooth Off"
            return
        }

        discoveredDevices.removeAll()
        isScanning = true
        connectionStatus = "Scanning..."

        // IMPORTANT: First check for devices already connected to the system
        // This catches devices paired via Settings > Bluetooth
        let alreadyConnected = centralManager.retrieveConnectedPeripherals(withServices: [heartRateServiceUUID])
        for peripheral in alreadyConnected {
            if !discoveredDevices.contains(where: { $0.identifier == peripheral.identifier }) {
                discoveredDevices.append(peripheral)
                print("Found already-connected device: \(peripheral.name ?? "Unknown")")
            }
        }

        // If we found already-connected devices, update status
        if !discoveredDevices.isEmpty {
            connectionStatus = "Found \(discoveredDevices.count) device(s)"
        }

        // Scan for devices - first with Heart Rate Service filter
        centralManager.scanForPeripherals(
            withServices: [heartRateServiceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )

        // After 3 seconds, also do a broader scan without service filter
        // Some devices don't advertise their services until connected
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, self.isScanning else { return }
            print("Starting broad scan for all BLE devices...")
            self.centralManager.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
        }

        // Stop scanning after 10 seconds
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.stopScanning()
        }
    }

    func stopScanning() {
        centralManager.stopScan()
        isScanning = false
        if !isConnected {
            connectionStatus = discoveredDevices.isEmpty ? "No Devices Found" : "Select Device"
        }
    }

    func connect(to peripheral: CBPeripheral) {
        stopScanning()
        connectionStatus = "Connecting..."
        connectedPeripheral = peripheral
        peripheral.delegate = self
        centralManager.connect(peripheral, options: nil)
    }

    func disconnect() {
        if let peripheral = connectedPeripheral {
            centralManager.cancelPeripheralConnection(peripheral)
        }
        stopMeasurement()
    }

    func startMeasurement() {
        // Reset HRV data
        validRRIntervals.removeAll()
        validPeakTimestamps.removeAll()
        validRelaxationScores.removeAll()
        rrDifferences.removeAll()
        calibrationIntervals.removeAll()
        rmssdHistory.removeAll()

        rmssd = 0
        rmssdAverage = 0
        instantaneousRMSSD = 0
        smoothedRMSSD = 0
        rmssdTrend = .neutral
        relaxationScore = -1
        isCalibrating = false
        baselineRRVariability = 0
        rmssdWithTimestamps.removeAll()

        // Reset RR tracking
        cumulativeRRTime = 0.0
        lastRRInterval = 0.0
        rrCumulativeTime = 0.0

        measurementStartTime = Date()
        measurementTime = 0

        // Start timer to update measurement time
        measurementTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self = self, let startTime = self.measurementStartTime else { return }
            self.measurementTime = Date().timeIntervalSince(startTime)
        }
    }

    func stopMeasurement() {
        measurementTimer?.invalidate()
        measurementTimer = nil
    }

    // MARK: - Private Methods
    private func processRRIntervals(_ intervals: [Double]) {
        guard !intervals.isEmpty else { return }

        print("📊 Received \(intervals.count) RR intervals: \(intervals.map { String(format: "%.0f", $0) })")

        for intervalMs in intervals {
            // Basic sanity check: 30-200 BPM = 300-2000ms
            guard intervalMs > 300 && intervalMs < 2000 else {
                print("⚠️ Rejected interval \(Int(intervalMs))ms - outside 300-2000ms range")
                continue
            }

            // Accumulate time for proper timestamp calculation
            cumulativeRRTime += intervalMs / 1000.0  // Convert to seconds
            let beatTimestamp = cumulativeRRTime

            // Update published cumulative time for timeline
            DispatchQueue.main.async {
                self.rrCumulativeTime = self.cumulativeRRTime
            }

            // Start calibration on first valid interval
            if !isCalibrating && calibrationIntervals.count < 5 {
                DispatchQueue.main.async {
                    self.isCalibrating = true
                }
            }

            // Artifact rejection using previous interval
            var isValidBeat = true
            if lastRRInterval > 0 {
                // Tighter bounds: 0.7x to 1.4x (allows ~30% variation)
                // This prevents accepting intervals that are nearly double (missed beat)
                // or half (false detection)
                let lowerBound = lastRRInterval * 0.7
                let upperBound = lastRRInterval * 1.4

                if intervalMs < lowerBound || intervalMs > upperBound {
                    // Check if this might be a missed beat (interval ~2x previous)
                    let missedBeatRatio = intervalMs / lastRRInterval
                    if missedBeatRatio > 1.8 && missedBeatRatio < 2.2 {
                        print("⚠️ Likely missed beat: \(Int(intervalMs))ms (~2x previous \(Int(lastRRInterval))ms)")
                    } else {
                        print("⚠️ Rejected: \(Int(intervalMs))ms (prev: \(Int(lastRRInterval))ms, ratio: \(String(format: "%.2f", intervalMs/lastRRInterval)))")
                    }
                    isValidBeat = false
                }
            }

            if isValidBeat {
                // Valid beat - calculate R-R difference for HRV
                if lastRRInterval > 0 {
                    let rrDifference = abs(intervalMs - lastRRInterval)
                    rrDifferences.append(rrDifference)
                    if rrDifferences.count > 7 {
                        rrDifferences.removeFirst()
                    }
                }

                // Update last valid interval
                lastRRInterval = intervalMs

                // Store valid interval and timestamp
                let currentScore = relaxationScore
                DispatchQueue.main.async {
                    self.validRRIntervals.append(intervalMs)
                    self.validPeakTimestamps.append(beatTimestamp)
                    self.validRelaxationScores.append(currentScore >= 0 ? currentScore : 50)

                    // Keep only last 10 seconds of data
                    let cutoffTime = beatTimestamp - 10.0
                    while self.validPeakTimestamps.first ?? 0 < cutoffTime {
                        self.validPeakTimestamps.removeFirst()
                        if !self.validRRIntervals.isEmpty {
                            self.validRRIntervals.removeFirst()
                        }
                        if !self.validRelaxationScores.isEmpty {
                            self.validRelaxationScores.removeFirst()
                        }
                    }

                    // Trigger heartbeat visual for valid beats
                    self.heartbeatDetected = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        self.heartbeatDetected = false
                    }
                }

                // Collect calibration data
                if isCalibrating {
                    calibrationIntervals.append(intervalMs)
                    print("📈 Calibration beat \(calibrationIntervals.count)/5: \(Int(intervalMs))ms")
                }

                // Check if calibration complete (5 beats)
                if isCalibrating && calibrationIntervals.count >= 5 {
                    calculateBaseline()
                    DispatchQueue.main.async {
                        self.isCalibrating = false
                    }
                    print("✅ Calibration complete! Baseline RR variability: \(String(format: "%.1f", baselineRRVariability))ms")
                }

                // Calculate beat-to-beat HRV
                if rrDifferences.count >= 1 {
                    calculateBeatToBeatHRV()
                }

                print("✓ Valid beat: \(Int(intervalMs))ms at t=\(String(format: "%.1f", beatTimestamp))s")
            }
        }
    }

    private func calculateBaseline() {
        guard calibrationIntervals.count >= 5 else { return }

        var rrDiffs: [Double] = []
        for i in 1..<calibrationIntervals.count {
            let diff = abs(calibrationIntervals[i] - calibrationIntervals[i-1])
            rrDiffs.append(diff)
        }

        baselineRRVariability = rrDiffs.reduce(0, +) / Double(rrDiffs.count)
    }

    private func calculateBeatToBeatHRV() {
        guard !rrDifferences.isEmpty else { return }

        // Exponential weights: 80%, 10%, 5%, 2.5%, 1%, 0.5%, 0.5%
        let weights: [Double] = [0.80, 0.10, 0.05, 0.025, 0.01, 0.005, 0.005]

        var weightedDiff: Double = 0.0
        let numDiffs = rrDifferences.count
        for i in 0..<numDiffs {
            let diffIndex = numDiffs - 1 - i
            let weightIndex = min(i, weights.count - 1)
            weightedDiff += rrDifferences[diffIndex] * weights[weightIndex]
        }

        // Normalize if we don't have 7 differences yet
        if numDiffs < weights.count {
            let usedWeights = Array(weights.prefix(numDiffs))
            let totalWeight = usedWeights.reduce(0, +)
            weightedDiff = weightedDiff / totalWeight
        }

        let b2bHrvValue = weightedDiff

        // Map weighted difference to relaxation score (0-100)
        var newScore: Double = 50.0

        if baselineRRVariability > 0 {
            let variabilityRatio = weightedDiff / baselineRRVariability

            if variabilityRatio < 0.5 {
                newScore = variabilityRatio * 60.0
            } else if variabilityRatio < 2.0 {
                newScore = 30.0 + (variabilityRatio - 0.5) * 33.33
            } else {
                newScore = 80.0 + min(20.0, (variabilityRatio - 2.0) * 10.0)
            }
        } else {
            newScore = min(100, max(0, (weightedDiff / 80.0) * 100))
        }

        // Instantaneous variability: weighted b2b — 80% weight on the latest RR diff,
        // declining for older diffs. Fires every beat, dominated by the just-measured value.
        let instantaneous = b2bHrvValue
        let currentTime = cumulativeRRTime

        // Update UI on main thread
        DispatchQueue.main.async {
            self.rmssd = b2bHrvValue
            self.relaxationScore = newScore

            if instantaneous > 0 {
                self.instantaneousRMSSD = instantaneous

                self.rmssdHistory.append(instantaneous)
                if self.rmssdHistory.count > 15 {
                    self.rmssdHistory.removeFirst()
                }

                if !self.rmssdHistory.isEmpty {
                    self.rmssdAverage = self.rmssdHistory.reduce(0, +) / Double(self.rmssdHistory.count)
                }

                // Store with timestamp for windowed averaging
                self.rmssdWithTimestamps.append((value: instantaneous, timestamp: currentTime))

                // Keep last 10s of history
                let cutoff = currentTime - 10.0
                self.rmssdWithTimestamps = self.rmssdWithTimestamps.filter { $0.timestamp >= cutoff }

                // Smooth line: moving average over the full retained window
                if !self.rmssdWithTimestamps.isEmpty {
                    self.smoothedRMSSD = self.rmssdWithTimestamps.map { $0.value }.reduce(0, +) / Double(self.rmssdWithTimestamps.count)
                    self.rmssdTrend = self.calculateTrend()
                }
            }
        }
    }

    private func calculateTrend() -> HRVTrend {
        // Need at least 6 samples for meaningful trend (3 in each half)
        guard rmssdWithTimestamps.count >= 6 else { return .neutral }

        let midpoint = rmssdWithTimestamps.count / 2
        let firstHalf = Array(rmssdWithTimestamps.prefix(midpoint))
        let secondHalf = Array(rmssdWithTimestamps.suffix(rmssdWithTimestamps.count - midpoint))

        let firstAvg = firstHalf.map { $0.value }.reduce(0, +) / Double(firstHalf.count)
        let secondAvg = secondHalf.map { $0.value }.reduce(0, +) / Double(secondHalf.count)

        // Calculate percentage change
        let percentChange = (secondAvg - firstAvg) / firstAvg * 100

        // Threshold: need >10% change to register as trend
        if percentChange > 10 {
            return .rising  // HRV increasing = relaxing
        } else if percentChange < -10 {
            return .falling  // HRV decreasing = straining
        } else {
            return .neutral
        }
    }

    // Get current smoothed RMSSD for a specific time window (for experiment phases)
    func getSmoothedRMSSD(windowSeconds: Double) -> Double {
        let cutoff = cumulativeRRTime - windowSeconds
        let windowData = rmssdWithTimestamps.filter { $0.timestamp >= cutoff }
        guard !windowData.isEmpty else { return smoothedRMSSD }
        return windowData.map { $0.value }.reduce(0, +) / Double(windowData.count)
    }
}

// MARK: - CBCentralManagerDelegate
extension BluetoothHRMManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            connectionStatus = "Ready to Scan"
        case .poweredOff:
            connectionStatus = "Bluetooth Off"
            isConnected = false
        case .unauthorized:
            connectionStatus = "Bluetooth Unauthorized"
        case .unsupported:
            connectionStatus = "Bluetooth Not Supported"
        default:
            connectionStatus = "Bluetooth Unavailable"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String : Any], rssi RSSI: NSNumber) {
        // Check if this looks like a heart rate monitor
        let name = peripheral.name?.lowercased() ?? ""
        let serviceUUIDs = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []

        // Accept if:
        // 1. It advertises Heart Rate Service, OR
        // 2. Name contains keywords suggesting it's a heart rate monitor
        let hasHeartRateService = serviceUUIDs.contains(heartRateServiceUUID)
        let nameKeywords = ["coospo", "heart", "hr", "hrm", "polar", "wahoo", "garmin", "fitbit", "h10", "h9", "oh1", "verity"]
        let nameMatchesHRM = nameKeywords.contains(where: { name.contains($0) })

        // For broad scan, only add devices that look like HRMs
        // For targeted scan (with service filter), add all discovered devices
        let shouldAdd = hasHeartRateService || nameMatchesHRM || !name.isEmpty

        if shouldAdd && !discoveredDevices.contains(where: { $0.identifier == peripheral.identifier }) {
            print("Discovered: \(peripheral.name ?? "Unknown") - Services: \(serviceUUIDs)")
            DispatchQueue.main.async {
                self.discoveredDevices.append(peripheral)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        DispatchQueue.main.async {
            self.isConnected = true
            self.deviceName = peripheral.name ?? "Unknown Device"
            self.connectionStatus = "Connected to \(self.deviceName)"
        }

        // Discover Heart Rate Service
        peripheral.discoverServices([heartRateServiceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        DispatchQueue.main.async {
            self.connectionStatus = "Connection Failed"
            self.isConnected = false
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        DispatchQueue.main.async {
            self.isConnected = false
            self.connectionStatus = "Disconnected"
            self.currentHeartRate = 0
            self.deviceName = ""
        }
        connectedPeripheral = nil
        heartRateCharacteristic = nil
    }
}

// MARK: - CBPeripheralDelegate
extension BluetoothHRMManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else { return }

        for service in services {
            if service.uuid == heartRateServiceUUID {
                // Discover characteristics
                peripheral.discoverCharacteristics(
                    [heartRateMeasurementUUID, bodySensorLocationUUID],
                    for: service
                )
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let characteristics = service.characteristics else { return }

        for characteristic in characteristics {
            if characteristic.uuid == heartRateMeasurementUUID {
                heartRateCharacteristic = characteristic
                // Subscribe to heart rate notifications
                peripheral.setNotifyValue(true, for: characteristic)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == heartRateMeasurementUUID,
              let data = characteristic.value else { return }

        // Parse heart rate measurement data
        let heartRateData = parseHeartRateMeasurement(data)

        DispatchQueue.main.async {
            self.currentHeartRate = heartRateData.heartRate
            self.latestRRIntervals = heartRateData.rrIntervals
        }

        // Process RR intervals for HRV (haptic is triggered inside for valid beats)
        if !heartRateData.rrIntervals.isEmpty {
            processRRIntervals(heartRateData.rrIntervals)
        }
    }

    private func parseHeartRateMeasurement(_ data: Data) -> (heartRate: Int, rrIntervals: [Double]) {
        var heartRate: Int = 0
        var rrIntervals: [Double] = []

        guard data.count >= 2 else { return (0, []) }

        let flags = data[0]

        // Bit 0: Heart Rate Value Format
        // 0 = UINT8, 1 = UINT16
        let isHeartRateUInt16 = (flags & 0x01) != 0

        // Bit 4: RR-Interval present
        let hasRRInterval = (flags & 0x10) != 0

        var offset = 1

        // Parse heart rate
        if isHeartRateUInt16 {
            if data.count >= offset + 2 {
                heartRate = Int(data[offset]) | (Int(data[offset + 1]) << 8)
                offset += 2
            }
        } else {
            heartRate = Int(data[offset])
            offset += 1
        }

        // Bit 3: Energy Expended present (skip if present)
        let hasEnergyExpended = (flags & 0x08) != 0
        if hasEnergyExpended {
            offset += 2
        }

        // Parse RR-Intervals (each is 2 bytes, in 1/1024 seconds)
        if hasRRInterval {
            while offset + 1 < data.count {
                let rrRaw = UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
                // Convert from 1/1024 seconds to milliseconds
                let rrMs = Double(rrRaw) / 1024.0 * 1000.0
                rrIntervals.append(rrMs)
                offset += 2
            }
        }

        return (heartRate, rrIntervals)
    }
}
