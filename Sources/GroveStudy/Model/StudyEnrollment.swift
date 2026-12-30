//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2025 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


public import Foundation
public import GroveStudyDefinition
public import SwiftData


/// Tracks a user's enrollment into a study.
@available(iOS 18, macOS 15, watchOS 11, *)
@Model
public final class StudyEnrollment: Identifiable {
    public typealias ID = UUID
    
    #Index<StudyEnrollment>([\.id])
    
    /// The primary key.
    @Attribute(.unique)
    public private(set) var id = UUID()
    
    /// The date when the participant enrolled into the study.
    ///
    /// This date is used as the reference for any relative date operations (e.g.: scheduling tasks relative to the start of someome's participation in a study).
    public private(set) var enrollmentDate: Date
    
    /// The identifier of the study.
    public private(set) var studyId: UUID
    /// The revision of the study.
    ///
    /// This property stores the current revision of the study as last seen by this object.
    public private(set) var studyRevision: UInt
    
    var studyBundleUrl: URL {
        StudyManager.studyBundlesDirectory.appendingPathComponent(self.id.uuidString, conformingTo: .studyBundle)
    }
    
    /// The study package for the currently **adopted** revision.
    ///
    /// - Note: In some circumstances (e.g., if the `StudyDefinition` schema changes, and this enrollment has yet to be
    ///     updated), this value may initially be `nil` until the app adopts a compatible revision with
    ///     ``StudyManager/adoptStudyRevision(_:)`` (discovery via ``StudyManager/informAboutStudies(_:)`` alone does
    ///     not refresh this package).
    @Transient public private(set) lazy var studyBundle: StudyBundle? = {
        try? .init(bundleUrl: studyBundleUrl)
    }()
    
    
    /// Creates a new `StudyEnrollment` object.
    init(enrollmentDate: Date, studyBundle: StudyBundle) throws {
        self.enrollmentDate = enrollmentDate
        self.studyId = studyBundle.studyDefinition.id
        self.studyRevision = studyBundle.studyDefinition.studyRevision
        try updateStudyBundle(studyBundle, performValidityChecks: false)
    }
    
    /// Updates the enrollment's `StudyDefinition` to a new revision, if necessary.
    ///
    /// - Note: Attempting to update to a different study, or attempting to downgrade to an older revision, will result in the function simply not doing anything.
    func updateStudyBundle(_ newBundle: StudyBundle) throws {
        try updateStudyBundle(newBundle, performValidityChecks: true)
    }
    
    
    private func updateStudyBundle(_ newBundle: StudyBundle, performValidityChecks: Bool) throws {
        guard !performValidityChecks || (newBundle.id == studyId && newBundle.studyDefinition.studyRevision > studyRevision) else {
            return
        }
        try newBundle.copy(to: studyBundleUrl)
        self.studyBundle = try .init(bundleUrl: self.studyBundleUrl)
        studyRevision = newBundle.studyDefinition.studyRevision
    }
}
