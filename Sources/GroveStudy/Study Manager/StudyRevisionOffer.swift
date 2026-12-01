//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_types_order
public import Foundation
public import GroveStudyDefinition


/// A newer study revision that has been discovered but not yet adopted.
///
/// Discovery does not change the enrollment, scheduled tasks, or HealthKit collection.
/// The app remains the local authority and must call ``StudyManager/adoptStudyRevision(_:)``
/// (after consent, when required) to commit the revision.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct StudyRevisionOffer: Sendable, Hashable {
    /// The enrollment that could adopt the offered revision.
    public let enrollmentId: StudyEnrollment.ID
    /// The study identity shared by the enrollment and offered bundle.
    public let studyId: StudyDefinition.ID
    /// The revision currently adopted by the enrollment.
    public let currentRevision: UInt
    /// The newer revision available for adoption.
    public let offeredRevision: UInt
    /// The study package the app supplied for discovery.
    public let studyBundle: StudyBundle


    /// Creates a revision offer.
    public init(
        enrollmentId: StudyEnrollment.ID,
        studyId: StudyDefinition.ID,
        currentRevision: UInt,
        offeredRevision: UInt,
        studyBundle: StudyBundle
    ) {
        self.enrollmentId = enrollmentId
        self.studyId = studyId
        self.currentRevision = currentRevision
        self.offeredRevision = offeredRevision
        self.studyBundle = studyBundle
    }
}


/// Whether an enrollment can adopt a discovered revision, and whether consent is recommended first.
///
/// GroveStudy does not present consent UI. Apps that need consent should obtain it before calling
/// ``StudyManager/adoptStudyRevision(_:)``.
@available(iOS 18, macOS 15, watchOS 11, *)
public enum StudyRevisionAdoptionEligibility: Sendable, Hashable {
    /// Adoption can proceed without a consent step.
    case readyToAdopt
    /// The offered revision introduces or changes consent material; the app should obtain consent first.
    case consentRecommended
}


/// Errors raised when adopting a study revision.
@available(iOS 18, macOS 15, watchOS 11, *)
public enum StudyRevisionAdoptionError: Error, LocalizedError, Hashable {
    /// No enrollment matches the offer.
    case enrollmentNotFound
    /// The offer's study identity does not match the enrollment.
    case studyMismatch
    /// The offered revision is not strictly newer than the adopted revision.
    case notANewerRevision
    /// The offer's enrollment or revision no longer matches persisted state (stale discovery result).
    case staleOffer


    public var errorDescription: String? {
        switch self {
        case .enrollmentNotFound:
            "No study enrollment matches the revision offer."
        case .studyMismatch:
            "The revision offer refers to a different study than the enrollment."
        case .notANewerRevision:
            "The offered study revision is not newer than the currently adopted revision."
        case .staleOffer:
            "The revision offer is stale relative to the current enrollment."
        }
    }
}
