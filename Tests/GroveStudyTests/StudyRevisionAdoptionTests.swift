//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
import Grove
import GroveHealthKit
import GroveLocalization
@_spi(APISupport)
@_spi(TestingSupport)
import GroveScheduler
@_spi(TestingSupport)
@testable import GroveStudy
@testable import GroveStudyDefinition
import GroveTesting
import Testing


// Supporting Spezi Standard for in-memory StudyManager wiring in the tests below.
private actor RevisionTestStandard: Standard, HealthKitConstraint {
    func handleNewSamples<Sample>(
        _ addedSamples: some Collection<Sample>,
        ofType sampleType: SampleType<Sample>
    ) async -> HealthKitAnchorCommitAction? {
        nil
    }

    func handleDeletedObjects<Sample>(
        _ deletedObjects: some Collection<HKDeletedObject>,
        ofType sampleType: SampleType<Sample>,
        deletedAfter: Date?
    ) async -> HealthKitAnchorCommitAction? {
        nil
    }
}


// Kept as an extension on `StudyManagerTests` so revision adoption shares that suite's `.serialized`
// ordering. A separate suite would race on `StudyManager.studyBundlesDirectory` with
// `removeOrphanedStudyBundles()` / suite deinits (see StudyTaskIdentifierMigrationTests).
extension StudyManagerTests {
    private static let revisionArticleComponentId = UUID()
    private static let revisionQuestionnaireComponentId = UUID()
    private static let revisionArticleScheduleId = UUID()
    private static let revisionQuestionnaireScheduleId = UUID()


    private static func makeRevisionBundle(
        studyId: UUID,
        revision: UInt,
        includeQuestionnaire: Bool,
        questionnaireSchedule: StudyDefinition.ComponentSchedule.ScheduleDefinition = .once(.event(.enrollment)),
        questionnaireCompletionPolicy: AllowedCompletionPolicy = .afterStart,
        consentFileRef: StudyBundle.FileReference? = nil,
        consentText: String = "Consent"
    ) throws -> StudyBundle {
        var components: [StudyDefinition.Component] = [
            .informational(.init(
                id: Self.revisionArticleComponentId,
                fileRef: .init(category: .informationalArticle, filename: "welcome", fileExtension: "md")
            ))
        ]
        var schedules: [StudyDefinition.ComponentSchedule] = [
            .init(
                id: Self.revisionArticleScheduleId,
                componentId: Self.revisionArticleComponentId,
                scheduleDefinition: .once(.event(.enrollment)),
                completionPolicy: .afterStart,
                notifications: .disabled
            )
        ]
        if includeQuestionnaire {
            components.append(
                .questionnaire(.init(
                    id: Self.revisionQuestionnaireComponentId,
                    fileRef: .init(category: .questionnaire, filename: "Valid", fileExtension: "json")
                ))
            )
            schedules.append(
                .init(
                    id: Self.revisionQuestionnaireScheduleId,
                    componentId: Self.revisionQuestionnaireComponentId,
                    scheduleDefinition: questionnaireSchedule,
                    completionPolicy: questionnaireCompletionPolicy,
                    notifications: .disabled
                )
            )
        }

        let definition = StudyDefinition(
            studyRevision: revision,
            metadata: .init(
                id: studyId,
                title: .init([.enUS: "Revision Study"]),
                explanationText: .init([.enUS: "Revision adoption tests"]),
                shortExplanationText: .init([.enUS: "Revision tests"]),
                participationCriterion: true,
                consentFileRef: consentFileRef
            ),
            components: components,
            componentSchedules: schedules
        )

        var files: [StudyBundle.FileResourceInput] = [
            try .init(
                fileRef: .init(category: .informationalArticle, filename: "welcome", fileExtension: "md"),
                localization: .init(language: .english, region: .unitedStates),
                contents: """
                    ---
                    title: Welcome Article
                    id: \(UUID().uuidString)
                    ---
                    """
            )
        ]
        if includeQuestionnaire {
            files.append(
                .init(
                    fileRef: .init(category: .questionnaire, filename: "Valid", fileExtension: "json"),
                    localization: .enUS,
                    contentsOf: try #require(Bundle.module.url(forResource: "Valid+en-US", withExtension: "json"))
                )
            )
        }
        if let consentFileRef {
            files.append(
                try .init(
                    fileRef: consentFileRef,
                    localization: .init(language: .english, region: .unitedStates),
                    contents: consentText
                )
            )
        }

        return try StudyBundle.writeToDisk(
            at: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, conformingTo: .studyBundle),
            definition: definition,
            files: files
        )
    }


    private static func resolvedRevisionManager() -> (StudyManager, Scheduler) {
        let scheduler = Scheduler(persistence: .inMemory)
        let studyManager = StudyManager(persistence: .inMemory)
        withDependencyResolution(standard: RevisionTestStandard()) {
            scheduler
            studyManager
        }
        return (studyManager, scheduler)
    }


    private static func recordedOutcomeIds(in scheduler: Scheduler) throws -> Set<UUID> {
        try Set(scheduler.queryAllOutcomes().map(\.id))
    }


    private static func questionnaireEvents(in scheduler: Scheduler) throws -> [Event] {
        let componentId = Self.revisionQuestionnaireComponentId.uuidString
        return try scheduler.queryEvents(for: Date.now..<Date.now.addingTimeInterval(7 * 24 * 60 * 60))
            .filter { $0.task.id.contains(componentId) }
    }


    private static func upcomingQuestionnaireEvent(in scheduler: Scheduler) throws -> Event? {
        let now = Date.now
        return try questionnaireEvents(in: scheduler).first { $0.occurrence.start > now }
    }


    private static func questionnaireTaskVersions(in scheduler: Scheduler) throws -> [GroveScheduler.Task] {
        let componentId = Self.revisionQuestionnaireComponentId.uuidString
        return try scheduler.queryAllTasks().filter { $0.id.contains(componentId) }
    }


    @Test("Discovery does not mutate the adopted revision")
    func discoveryDoesNotMutate() async throws {
        let (studyManager, scheduler) = Self.resolvedRevisionManager()
        let studyId = UUID()
        let rev1 = try Self.makeRevisionBundle(studyId: studyId, revision: 1, includeQuestionnaire: true)
        let rev2 = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false)

        try await studyManager.enroll(in: rev1)
        let tasksBefore = try scheduler.queryAllTasks().map(\.id).sorted()
        let enrollment = try #require(studyManager.studyEnrollments.first)

        let offers = try studyManager.informAboutStudies([rev2])
        #expect(offers.count == 1)
        #expect(offers[0].currentRevision == 1)
        #expect(offers[0].offeredRevision == 2)
        #expect(enrollment.studyRevision == 1)
        #expect(try #require(enrollment.studyBundle).studyDefinition.studyRevision == 1)
        #expect(try scheduler.queryAllTasks().map(\.id).sorted() == tasksBefore)
    }


    @Test("Eligibility recommends consent when consent material changes")
    func eligibilityConsentHint() async throws {
        let (studyManager, _) = Self.resolvedRevisionManager()
        let studyId = UUID()
        let consentV1 = StudyBundle.FileReference(category: .consent, filename: "Consent", fileExtension: "md")
        let consentV2 = StudyBundle.FileReference(category: .consent, filename: "ConsentV2", fileExtension: "md")
        let rev1 = try Self.makeRevisionBundle(studyId: studyId, revision: 1, includeQuestionnaire: true, consentFileRef: consentV1)
        let rev2SameConsent = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false, consentFileRef: consentV1)
        let rev2ChangedConsentText = try Self.makeRevisionBundle(
            studyId: studyId,
            revision: 2,
            includeQuestionnaire: false,
            consentFileRef: consentV1,
            consentText: "Updated consent"
        )
        let rev2NewConsent = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false, consentFileRef: consentV2)
        let rev2NoConsent = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false, consentFileRef: nil)

        try await studyManager.enroll(in: rev1)

        let readyOffer = try #require(try studyManager.informAboutStudies([rev2SameConsent]).first)
        #expect(studyManager.adoptionEligibility(for: readyOffer) == .readyToAdopt)

        let changedTextOffer = try #require(try studyManager.informAboutStudies([rev2ChangedConsentText]).first)
        #expect(studyManager.adoptionEligibility(for: changedTextOffer) == .consentRecommended)

        let consentOffer = try #require(try studyManager.informAboutStudies([rev2NewConsent]).first)
        #expect(studyManager.adoptionEligibility(for: consentOffer) == .consentRecommended)

        let droppedConsentOffer = try #require(try studyManager.informAboutStudies([rev2NoConsent]).first)
        #expect(studyManager.adoptionEligibility(for: droppedConsentOffer) == .readyToAdopt)
    }


    @Test("Explicit adopt advances the enrollment")
    func explicitAdoptAdvances() async throws {
        let (studyManager, scheduler) = Self.resolvedRevisionManager()
        let studyId = UUID()
        let rev1 = try Self.makeRevisionBundle(studyId: studyId, revision: 1, includeQuestionnaire: true)
        let rev2 = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false)

        try await studyManager.enroll(in: rev1)
        let offer = try #require(try studyManager.informAboutStudies([rev2]).first)
        try await studyManager.adoptStudyRevision(offer)

        let enrollment = try #require(studyManager.studyEnrollments.first)
        #expect(enrollment.studyRevision == 2)
        #expect(try #require(enrollment.studyBundle).studyDefinition.studyRevision == 2)
        let taskIds = try scheduler.queryAllTasks().map(\.id)
        #expect(taskIds.contains { $0.contains(Self.revisionArticleComponentId.uuidString) })
        #expect(!taskIds.contains { $0.contains(Self.revisionQuestionnaireComponentId.uuidString) })
    }


    @Test("Adoption retains completed outcomes from the earlier revision")
    func adoptionRetainsCompletedOutcomes() async throws {
        let (studyManager, scheduler) = Self.resolvedRevisionManager()
        let studyId = UUID()
        let rev1 = try Self.makeRevisionBundle(studyId: studyId, revision: 1, includeQuestionnaire: true)
        let rev2 = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false)

        try await studyManager.enroll(in: rev1)
        let cal = Calendar.current
        let today = try cal.rangeOfDay(for: .now)
        let events = try scheduler.queryEvents(for: today)
        let welcome = try #require(events.first { String(localized: $0.task.title) == "Welcome Article" })
        let outcomeId = try welcome.complete(ignoreCompletionPolicy: true).id
        try scheduler.context.save()
        #expect(try Self.recordedOutcomeIds(in: scheduler).contains(outcomeId))

        let offer = try #require(try studyManager.informAboutStudies([rev2]).first)
        try await studyManager.adoptStudyRevision(offer)

        #expect(try Self.recordedOutcomeIds(in: scheduler).contains(outcomeId))
        #expect(try #require(studyManager.studyEnrollments.first).studyRevision == 2)
    }


    @Test("Adoption keeps upcoming events completed ahead of time")
    func adoptionKeepsEarlyCompletions() async throws {
        let (studyManager, scheduler) = Self.resolvedRevisionManager()
        let studyId = UUID()
        let rev1 = try Self.makeRevisionBundle(
            studyId: studyId,
            revision: 1,
            includeQuestionnaire: true,
            questionnaireSchedule: .repeated(.daily(hour: 9, minute: 0)),
            questionnaireCompletionPolicy: .anytime
        )
        let rev2 = try Self.makeRevisionBundle(
            studyId: studyId,
            revision: 2,
            includeQuestionnaire: true,
            questionnaireSchedule: .repeated(.daily(hour: 10, minute: 0)),
            questionnaireCompletionPolicy: .anytime
        )

        try await studyManager.enroll(in: rev1)
        let upcoming = try #require(try Self.upcomingQuestionnaireEvent(in: scheduler))
        let outcomeId = try upcoming.complete(ignoreCompletionPolicy: true).id
        try scheduler.context.save()

        let offer = try #require(try studyManager.informAboutStudies([rev2]).first)
        try await studyManager.adoptStudyRevision(offer)

        #expect(try Self.recordedOutcomeIds(in: scheduler).contains(outcomeId))
        #expect(try Self.questionnaireEvents(in: scheduler).contains { $0.outcome?.id == outcomeId })
        #expect(try #require(studyManager.studyEnrollments.first).studyRevision == 2)
    }


    @Test("Adoption retires removed components that have recorded outcomes")
    func adoptionRetiresRemovedComponents() async throws {
        let (studyManager, scheduler) = Self.resolvedRevisionManager()
        let studyId = UUID()
        let rev1 = try Self.makeRevisionBundle(
            studyId: studyId,
            revision: 1,
            includeQuestionnaire: true,
            questionnaireSchedule: .repeated(.daily(hour: 9, minute: 0)),
            questionnaireCompletionPolicy: .anytime
        )
        let rev2 = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false)

        try await studyManager.enroll(in: rev1)
        let upcoming = try #require(try Self.upcomingQuestionnaireEvent(in: scheduler))
        let outcomeId = try upcoming.complete(ignoreCompletionPolicy: true).id
        try scheduler.context.save()

        let offer = try #require(try studyManager.informAboutStudies([rev2]).first)
        try await studyManager.adoptStudyRevision(offer)

        #expect(try Self.recordedOutcomeIds(in: scheduler).contains(outcomeId))
        let remainingEvents = try Self.questionnaireEvents(in: scheduler)
        #expect(remainingEvents.allSatisfy { $0.isCompleted })
        #expect(remainingEvents.count <= 1)
        let latestVersion = try #require(try Self.questionnaireTaskVersions(in: scheduler).first { $0.nextVersion == nil })
        #expect(!latestVersion.scheduleNotifications)

        // Re-registering the study's tasks must not keep appending retirement versions.
        let versionCount = try Self.questionnaireTaskVersions(in: scheduler).count
        studyManager.preferredLocale = Locale(identifier: "de_DE")
        #expect(try Self.questionnaireTaskVersions(in: scheduler).count == versionCount)
    }


    @Test("One-call convenience adopts only the newest of several revisions")
    func oneCallConvenienceAdoptsNewestRevision() async throws {
        let (studyManager, _) = Self.resolvedRevisionManager()
        let studyId = UUID()
        let rev1 = try Self.makeRevisionBundle(studyId: studyId, revision: 1, includeQuestionnaire: true)
        let rev2 = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false)
        let rev3 = try Self.makeRevisionBundle(studyId: studyId, revision: 3, includeQuestionnaire: true)

        try await studyManager.enroll(in: rev1)
        try await studyManager.informAboutStudiesAndAdopt([rev2, rev3])
        #expect(try #require(studyManager.studyEnrollments.first).studyRevision == 3)
    }


    @Test("One-call convenience adopts discovered revisions")
    func oneCallConvenienceAdopts() async throws {
        let (studyManager, _) = Self.resolvedRevisionManager()
        let studyId = UUID()
        let rev1 = try Self.makeRevisionBundle(studyId: studyId, revision: 1, includeQuestionnaire: true)
        let rev2 = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false)

        try await studyManager.enroll(in: rev1)
        try await studyManager.informAboutStudiesAndAdopt([rev2])
        #expect(try #require(studyManager.studyEnrollments.first).studyRevision == 2)
    }


    @Test("Enroll does not silently upgrade an existing enrollment")
    func enrollDoesNotSilentlyUpgrade() async throws {
        let (studyManager, _) = Self.resolvedRevisionManager()
        let studyId = UUID()
        let rev1 = try Self.makeRevisionBundle(studyId: studyId, revision: 1, includeQuestionnaire: true)
        let rev2 = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false)

        try await studyManager.enroll(in: rev1)
        try await studyManager.enroll(in: rev2)
        #expect(try #require(studyManager.studyEnrollments.first).studyRevision == 1)
    }


    @Test("Adoption rejects stale and mismatched offers")
    func adoptionRejectsInvalidOffers() async throws {
        let (studyManager, _) = Self.resolvedRevisionManager()
        let studyId = UUID()
        let rev1 = try Self.makeRevisionBundle(studyId: studyId, revision: 1, includeQuestionnaire: true)
        let rev2 = try Self.makeRevisionBundle(studyId: studyId, revision: 2, includeQuestionnaire: false)

        try await studyManager.enroll(in: rev1)
        let offer = try #require(try studyManager.informAboutStudies([rev2]).first)
        try await studyManager.adoptStudyRevision(offer)

        await #expect(throws: StudyRevisionAdoptionError.staleOffer) {
            try await studyManager.adoptStudyRevision(offer)
        }

        let missingEnrollment = StudyRevisionOffer(
            enrollmentId: UUID(),
            studyId: studyId,
            currentRevision: 1,
            offeredRevision: 2,
            studyBundle: rev2
        )
        await #expect(throws: StudyRevisionAdoptionError.enrollmentNotFound) {
            try await studyManager.adoptStudyRevision(missingEnrollment)
        }

        #expect(try studyManager.informAboutStudies([]).isEmpty)
    }
}
#endif
