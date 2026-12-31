//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// Declares a property for something that an app attaches to a task.
///
/// ```swift
/// extension TaskDefinition.UserInfo {
///     @UserInfoEntry var device: Device?
///     @UserInfoEntry var attempts: Int = 3
///     @UserInfoEntry(key: "dosage-plan") var plan: DosagePlan?
/// }
/// ```
///
/// The type has to be `Codable`. ``TaskDefinition/UserInfo-swift.struct`` describes how the values are stored.
///
/// The property is either optional, or it has a default value, which it has as long as nothing is stored. The default value itself isn't stored.
///
/// - Parameter key: The key with which the value is stored. It can only contain ASCII characters without spaces. Without one, it is the name of the property.
///     Set it before you rename the property, because the values that are already stored would otherwise not be found any more.
@attached(accessor, names: named(get), named(set))
public macro UserInfoEntry(key: StaticString? = nil) = #externalMacro(module: "GroveSchedulerMacros", type: "UserInfoEntryMacro")
