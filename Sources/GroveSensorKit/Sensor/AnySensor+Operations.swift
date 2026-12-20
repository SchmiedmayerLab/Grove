//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2025 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_types_order

public import GroveFoundation
private import OSLog
public import SensorKit


/// Controls how samples should be batched when performing an anchored fetch.
@available(iOS 18, macOS 15, watchOS 11, *)
public enum BatchSize: Hashable, Sendable {
    /// Each batch should contain `numSamples` samples.
    ///
    /// - Note: When using the ``AnchoredFetcher`` to fetch batches of samples, individual batches might be slightly larger than the limit defined here.
    ///     For ECG sessions assembled within ``SensorKitECGProcessingLimits``, a sample is one session, and a batch also ends where those limits are reached.
    case numberOfSamples(_ numSamples: Int)
    
    /// Each batch should contain the samples from a time period of length `duration`.
    ///
    /// - Important: `duration` must be greater than zero.
    case timeInterval(_ duration: Duration)
    
    @inlinable internal static var `default`: Self {
        .numberOfSamples(100_000)
    }

    /// Whether ECG batches of this size are assembled from whole sessions across fetch results, which needs a sample
    /// count and `limits`.
    func assemblesECGSessions(within limits: SensorKitECGProcessingLimits?) -> Bool {
        if case .numberOfSamples = self {
            limits != nil
        } else {
            false
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension AnySensor {
    /// The sensor's current authorization status.
    @inlinable public var authorizationStatus: SRAuthorizationStatus {
        SRSensorReader(self).authorizationStatus
    }
    
    /// Tells SensorKit to start data collection for this sensor.
    public func startRecording() async throws {
        let reader = SRSensorReader(self)
        let delegate = StartStopRecordingDelegate(sensor: self)
        reader.delegate = delegate
        // SRSensorReader.delegate is weak; keep the delegate (and reader) alive until the
        // XPC round-trip has resumed the continuation, otherwise the callback may be dropped
        // and the continuation leaked.
        // (same for all other similar functions in this file.)
        defer {
            withExtendedLifetime((reader, delegate)) {}
        }
        try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            reader.startRecording()
        }
    }
    
    /// Tells SensorKit to stop data collection for this sensor.
    public func stopRecording() async throws {
        let reader = SRSensorReader(self)
        let delegate = StartStopRecordingDelegate(sensor: self)
        reader.delegate = delegate
        // see `startRecording()` re delegate/reader lifetimes.
        defer {
            withExtendedLifetime((reader, delegate)) {}
        }
        try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            reader.stopRecording()
        }
    }
    
    /// Validates the caller's authority on the main actor immediately before issuing the stop command.
    /// The method returns after SensorKit acknowledges the command.
    @MainActor
    public func stopRecording(checking check: @MainActor () throws -> Void) async throws {
        let reader = SRSensorReader(self)
        let delegate = StartStopRecordingDelegate(sensor: self)
        reader.delegate = delegate
        defer {
            withExtendedLifetime((reader, delegate)) {}
        }
        try await issueRecordingStop(checking: check) { continuation in
            delegate.continuation = continuation
            reader.stopRecording()
        }
    }

    /// Fetches a list of all devices that collect data for this sensor.
    public func fetchDevices() async throws -> sending [SRDevice] {
        let reader = SRSensorReader(self)
        let delegate = DevicesFetcherDelegate(sensor: self)
        reader.delegate = delegate
        // see `startRecording()` re delegate/reader lifetimes.
        defer {
            withExtendedLifetime((reader, delegate)) {}
        }
        return try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            reader.fetchDevices()
        }
    }
    
    /// Fetches data from SensorKit.
    ///
    /// - parameter device: The `SRDevice` whose data should be queried. Use ``fetchDevices()`` to obtain the list of devices for which the sensor currently has data.
    /// - parameter timeRange: The time range for which data should be queried. Note that if this overlaps with the sensor's quarantine period, it may get clamped.
    /// - returns: The sensor's samples, processed into their ``SensorKitSampleSafeRepresentation``s.
    public func fetch(from device: SRDevice, timeRange: Range<Date>) async throws -> [Sample.SafeRepresentation] {
        try await fetchNamingSourceDevices(from: device, timeRange: timeRange).samples
    }

    /// ``fetch(from:timeRange:)``, keeping the peripherals SensorKit named for the samples.
    func fetchNamingSourceDevices(
        from device: SRDevice,
        timeRange: Range<Date>
    ) async throws -> SensorKit.FetchedSamples<Sample.SafeRepresentation> {
        let reader = SRSensorReader(self)
        let delegate = SamplesFetcherDelegate(self)
        // see `startRecording()` re delegate/reader lifetimes.
        defer {
            withExtendedLifetime((reader, delegate)) {}
        }
        return try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            reader.delegate = delegate
            let fetchRequest = SRFetchRequest()
            fetchRequest.device = device
            fetchRequest.from = .fromCFAbsoluteTime(_cf: timeRange.lowerBound.timeIntervalSinceReferenceDate)
            fetchRequest.to = .fromCFAbsoluteTime(_cf: timeRange.upperBound.timeIntervalSinceReferenceDate)
            reader.fetch(fetchRequest)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension AnySensor {
    /// Fetches data from SensorKit.
    ///
    /// - parameter device: The `SRDevice` whose data should be queried. Use ``fetchDevices()`` to obtain the list of devices for which the sensor currently has data.
    /// - parameter fetchDuration: The time duration specifying how much data should be fetched, going back from the sensor's current quarantine begin.
    ///     E.g.: if fetch data from a sensor with a 24 hour quarantine period, and specify `.hours(12)` for the fetch duration, this function will fetch data in the time range `now-36h` to `now-24h`.
    /// - returns: The sensor's samples, processed into their ``SensorKitSampleSafeRepresentation``s.
    @inlinable
    public func fetch(from device: SRDevice, mostRecentAvailable fetchDuration: Duration) async throws -> [Sample.SafeRepresentation] {
        let endDate = self.currentQuarantineBegin
        let startDate = endDate.addingTimeInterval(-fetchDuration.timeInterval)
        return try await fetch(from: device, timeRange: startDate..<endDate)
    }
}


@MainActor
func issueRecordingStop(
    checking check: @MainActor () throws -> Void,
    command: @MainActor (CheckedContinuation<Void, any Error>) -> Void
) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        do {
            try check()
        } catch {
            continuation.resume(throwing: error)
            return
        }
        command(continuation)
    }
}


// MARK: SRSensorReader Delegates

@available(iOS 18, macOS 15, watchOS 11, *)
private final class StartStopRecordingDelegate: NSObject, SRSensorReaderDelegate {
    let sensor: any AnySensor
    var continuation: CheckedContinuation<Void, any Error>?
    
    init(sensor: any AnySensor) {
        self.sensor = sensor
    }
    
    func sensorReaderWillStartRecording(_ reader: SRSensorReader) {
        continuation?.resume()
        continuation = nil
    }
    
    func sensorReaderDidStopRecording(_ reader: SRSensorReader) {
        continuation?.resume()
        continuation = nil
    }
    
    func sensorReader(_ reader: SRSensorReader, startRecordingFailedWithError error: any Error) {
        continuation?.resume(throwing: SensorKit.SensorKitError(error, sensor: sensor))
        continuation = nil
    }
    
    func sensorReader(_ reader: SRSensorReader, stopRecordingFailedWithError error: any Error) {
        continuation?.resume(throwing: SensorKit.SensorKitError(error, sensor: sensor))
        continuation = nil
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
private final class DevicesFetcherDelegate: NSObject, SRSensorReaderDelegate {
    let sensor: any AnySensor
    var continuation: CheckedContinuation<[SRDevice], any Error>?
    
    init(sensor: any AnySensor) {
        self.sensor = sensor
    }
    
    func sensorReader(_ reader: SRSensorReader, didFetch devices: [SRDevice]) {
        #if compiler(<6.4)
        // Before the iOS 27 SDK, `SRDevice` isn't `Sendable`. SensorKit owns these immutable device descriptors. The
        // continuation transfers the array to the awaiting caller and this delegate does not retain or mutate it afterwards.
        nonisolated(unsafe) let devices = devices
        #endif
        continuation?.resume(returning: devices)
        continuation = nil
    }
    
    func sensorReader(_ reader: SRSensorReader, fetchDevicesDidFailWithError error: any Error) {
        continuation?.resume(throwing: SensorKit.SensorKitError(error, sensor: sensor))
        continuation = nil
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
final class SamplesFetcherDelegate<Sample: SensorKitSampleProtocol>: NSObject, SRSensorReaderDelegate {
    private enum FetchError: Error {
        case unableToCopyResult
    }

    private let logger = Logger(subsystem: "org.grovealliance.sensorKit", category: "SamplesFetcherDelegate")
    private let sensor: Sensor<Sample>
    var continuation: CheckedContinuation<SensorKit.FetchedSamples<Sample.SafeRepresentation>, any Error>?
    private var results: [SensorKit.FetchResult<Sample>] = []
    
    init(_ sensor: some AnySensor<Sample>) {
        self.sensor = Sensor(sensor)
    }
    
    func sensorReader(_ reader: SRSensorReader, fetching fetchRequest: SRFetchRequest, didFetchResult result: SRFetchResult<AnyObject>) -> Bool {
        // The docs say that "If the caller needs to access the result at a later time, it must be copied not merely retained".
        guard let result = result.copy() as? SRFetchResult<AnyObject> else {
            fail(FetchError.unableToCopyResult)
            return false
        }
        return process {
            try SensorKit.FetchResult(result, for: sensor)
        }
    }

    func process(sample object: AnyObject, timestamp: SRAbsoluteTime, sourceDevice: SensorKit.SourceDeviceInfo? = nil) -> Bool {
        process {
            try SensorKit.FetchResult(sample: object, timestamp: timestamp, sourceDevice: sourceDevice, for: sensor)
        }
    }

    private func process(_ fetchResult: () throws -> SensorKit.FetchResult<Sample>) -> Bool {
        do {
            results.append(try fetchResult())
        } catch {
            logger.error(
                "SensorKit fetch-result processing failed; error type: \(String(reflecting: type(of: error)), privacy: .public)"
            )
            // Treat an uninterpretable native result as a failed fetch. Returning success here can
            // make an all-malformed interval appear empty and advance an anchored fetch past it.
            fail(error)
            return false
        }
        return true
    }
    
    func sensorReader(_ reader: SRSensorReader, fetching fetchRequest: SRFetchRequest, failedWithError error: any Error) {
        fail(error)
    }

    private func fail(_ error: any Error) {
        continuation?.resume(throwing: error)
        results = []
        continuation = nil
    }
    
    func sensorReader(_ reader: SRSensorReader, didCompleteFetch fetchRequest: SRFetchRequest) {
        completeFetch()
    }

    /// Resumes the fetch with every result processed so far.
    func completeFetch() {
        guard let continuation else {
            self.results = []
            return
        }
        nonisolated(unsafe) let results = results
        autoreleasepool {
            let samples = SensorKit.FetchResultsIterator(results).lazy.map {
                (timestamp: $0, sample: unsafeDowncast($1, to: Sample.SafeRepresentationProcessingInput.self))
            }
            do {
                let processedResults: [Sample.SafeRepresentation] = try Sample.processIntoSafeRepresentation(samples)
                continuation.resume(returning: SensorKit.FetchedSamples(
                    samples: processedResults,
                    sourceDevices: sourceDevices(of: results),
                    sourceDevicesSuppliedEverySample: sourceDevicesSuppliedEverySample(of: results)
                ))
            } catch {
                continuation.resume(throwing: error)
            }
            self.results = []
            self.continuation = nil
        }
    }

    /// The distinct peripherals `results` name for their samples, in the order they first appear.
    private func sourceDevices(of results: [SensorKit.FetchResult<Sample>]) -> [SensorKit.SourceDeviceInfo] {
        var sourceDevices: [SensorKit.SourceDeviceInfo] = []
        for result in results where !result.isEmpty {
            if let sourceDevice = result.sourceDevice, !sourceDevices.contains(sourceDevice) {
                sourceDevices.append(sourceDevice)
            }
        }
        return sourceDevices
    }

    /// Whether `results` name a peripheral for every one of them that holds samples.
    private func sourceDevicesSuppliedEverySample(of results: [SensorKit.FetchResult<Sample>]) -> Bool {
        let withSamples = results.filter { !$0.isEmpty }
        return !withSamples.isEmpty && withSamples.allSatisfy { $0.sourceDevice != nil }
    }
}
