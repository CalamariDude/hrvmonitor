import SwiftUI
import Charts
import CoreBluetooth

struct ContentView: View {
    @StateObject private var hrm = BluetoothHRMManager()
    @State private var samples: [HRVSample] = []
    @State private var isMeasuring = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                statusBar
                if hrm.isConnected {
                    metrics
                    chart
                    controls
                } else {
                    devicePicker
                }
            }
            .padding()
            .navigationTitle("HRV")
            .onReceive(hrm.$instantaneousRMSSD) { value in
                guard isMeasuring, value > 0 else { return }
                samples.append(HRVSample(
                    time: hrm.rrCumulativeTime,
                    fast: value,
                    smooth: hrm.smoothedRMSSD
                ))
                let cutoff = hrm.rrCumulativeTime - 120
                samples.removeAll { $0.time < cutoff }
            }
        }
    }

    private var statusBar: some View {
        HStack {
            Circle()
                .fill(hrm.isConnected ? .green : .gray)
                .frame(width: 10, height: 10)
            Text(hrm.connectionStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if hrm.isConnected {
                Button("Disconnect") { hrm.disconnect() }
                    .font(.caption)
            }
        }
    }

    private var metrics: some View {
        HStack(spacing: 32) {
            metric(label: "BPM", value: "\(hrm.currentHeartRate)", tint: .red)
            metric(label: "HRV (live)", value: String(format: "%.0f", hrm.instantaneousRMSSD), tint: .blue)
            metric(label: "avg", value: String(format: "%.0f", hrm.smoothedRMSSD), tint: .indigo)
        }
        .padding(.vertical, 8)
    }

    private func metric(label: String, value: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 56, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var chart: some View {
        Chart(samples) { sample in
            LineMark(
                x: .value("Time", sample.time),
                y: .value("HRV", sample.fast),
                series: .value("Series", "live")
            )
            .foregroundStyle(.blue.opacity(0.45))
            .lineStyle(StrokeStyle(lineWidth: 1.2))

            LineMark(
                x: .value("Time", sample.time),
                y: .value("HRV", sample.smooth),
                series: .value("Series", "avg")
            )
            .interpolationMethod(.catmullRom)
            .foregroundStyle(.indigo)
            .lineStyle(StrokeStyle(lineWidth: 2.5))
        }
        .chartYAxisLabel("ms")
        .chartXAxis {
            AxisMarks(values: .automatic) { _ in
                AxisGridLine()
                AxisTick()
            }
        }
        .frame(minHeight: 220)
    }

    private var controls: some View {
        Button {
            if isMeasuring {
                hrm.stopMeasurement()
                isMeasuring = false
            } else {
                samples.removeAll()
                hrm.startMeasurement()
                isMeasuring = true
            }
        } label: {
            Text(isMeasuring ? "Stop" : "Start Measurement")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding()
                .background(isMeasuring ? Color.red : Color.blue, in: .rect(cornerRadius: 12))
                .foregroundStyle(.white)
        }
    }

    private var devicePicker: some View {
        VStack(spacing: 16) {
            Button {
                hrm.startScanning()
            } label: {
                Label(hrm.isScanning ? "Scanning…" : "Scan for HRM", systemImage: "antenna.radiowaves.left.and.right")
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(.blue, in: .rect(cornerRadius: 12))
                    .foregroundStyle(.white)
            }
            .disabled(hrm.isScanning)

            if !hrm.discoveredDevices.isEmpty {
                List(hrm.discoveredDevices, id: \.identifier) { device in
                    Button {
                        hrm.connect(to: device)
                    } label: {
                        HStack {
                            Text(device.name ?? "Unknown")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .listStyle(.plain)
                .frame(minHeight: 200)
            } else {
                Spacer()
                Text("No devices found")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }
}

struct HRVSample: Identifiable {
    let id = UUID()
    let time: Double
    let fast: Double
    let smooth: Double
}

#Preview {
    ContentView()
}
