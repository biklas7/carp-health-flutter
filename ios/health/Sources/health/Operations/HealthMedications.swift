import CryptoKit
import Flutter
import HealthKit

/// The medications people track in the Health app, and their access, iOS 26 and later.
///
/// HealthKit lets apps read medications and their dose events but not write them. Access is per
/// medication: the app asks with requestPerObjectReadAuthorization, which shows a sheet listing the
/// medications every time it is called, and the person picks which ones the app may read. The dose
/// events of those medications can then be read as MEDICATION_DOSE_EVENT samples. Requesting read or
/// write access to the dose event type with requestAuthorization raises an exception, so
/// requestAuthorization leaves it out.
class HealthMedications {
    let healthStore: HKHealthStore

    init(healthStore: HKHealthStore) {
        self.healthStore = healthStore
    }

    /// Whether this device can read medications: iOS 26 or later, with a plugin built with the iOS 26 SDK.
    static var isAvailable: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return HKHealthStore.isHealthDataAvailable()
        }
        #endif
        return false
    }

    /// Replies whether medications can be read on this device.
    func isMedicationsAvailable(result: @escaping FlutterResult) {
        result(HealthMedications.isAvailable)
    }

    /// Shows the sheet where the person picks the medications the app may read. Replies true once
    /// they confirm it and false if they cancel it. It does not tell which medications were picked:
    /// read them with getMedications.
    func requestMedicationsAuthorization(result: @escaping FlutterResult) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            healthStore.requestPerObjectReadAuthorization(
                for: HKObjectType.userAnnotatedMedicationType(), predicate: nil
            ) { success, error in
                DispatchQueue.main.async {
                    if let error {
                        result(HealthUtilities.flutterError(
                            for: error, operation: "requesting medications authorization",
                            fallbackCode: "PERMISSION_ERROR"
                        ))
                    } else {
                        result(success)
                    }
                }
            }
            return
        }
        #endif
        result(Self.notSupported())
    }

    /// Replies the medications the app may read, as maps (see medicationDictionary).
    /// - Parameter call: arguments with an optional 'includeArchived' bool (default true)
    func getMedications(call: FlutterMethodCall, result: @escaping FlutterResult) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let arguments = call.arguments as? NSDictionary
            let includeArchived = (arguments?["includeArchived"] as? Bool) ?? true
            let predicate = includeArchived
                ? nil : HKQuery.predicateForUserAnnotatedMedications(isArchived: false)
            let descriptor = HKUserAnnotatedMedicationQueryDescriptor(predicate: predicate)
            Task {
                do {
                    let medications = try await descriptor.result(for: healthStore)
                    let maps = try medications.map { try HealthMedications.medicationDictionary($0) }
                    DispatchQueue.main.async { result(maps) }
                } catch let error as PluginError {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "HEALTH_ERROR", message: error.message, details: nil))
                    }
                } catch {
                    DispatchQueue.main.async {
                        if HealthUtilities.isNoData(error) {
                            result([])
                        } else {
                            result(HealthUtilities.flutterError(for: error, operation: "getting medications"))
                        }
                    }
                }
            }
            return
        }
        #endif
        result(Self.notSupported())
    }

    private static func notSupported() -> FlutterError {
        FlutterError(
            code: "NOT_SUPPORTED",
            message: "Medications are only available on iOS 26 and later",
            details: nil
        )
    }

    #if compiler(>=6.2)
    /// A medication as the Dart side parses it.
    @available(iOS 26.0, *)
    static func medicationDictionary(_ medication: HKUserAnnotatedMedication) throws -> [String: Any] {
        let concept = medication.medication
        guard let id = conceptId(concept.identifier) else {
            throw PluginError(message: "Could not identify the medication \(concept.displayText)")
        }
        // relatedCodings is a set: sort it, so that two reads of a medication are equal.
        let codings = concept.relatedCodings.sorted {
            ($0.system, $0.code, $0.version ?? "") < ($1.system, $1.code, $1.version ?? "")
        }
        return [
            "id": id,
            "display_text": concept.displayText,
            "nickname": medication.nickname as Any,
            "general_form": generalFormName(concept.generalForm),
            "is_archived": medication.isArchived,
            "has_schedule": medication.hasSchedule,
            "codings": codings.map { coding -> [String: Any] in
                ["system": coding.system, "version": coding.version as Any, "code": coding.code]
            },
        ]
    }

    /// Dose events as the Dart side parses them: the keys every sample has, and the dose's own.
    @available(iOS 26.0, *)
    static func doseEventDictionaries(_ samples: [HKMedicationDoseEvent]) -> [NSDictionary] {
        samples.map { sample -> NSDictionary in
            [
                "uuid": "\(sample.uuid)",
                "value": sample.doseQuantity ?? 0,
                "date_from": Int(sample.startDate.timeIntervalSince1970 * 1000),
                "date_to": Int(sample.endDate.timeIntervalSince1970 * 1000),
                "source_id": sample.sourceRevision.source.bundleIdentifier,
                "source_name": sample.sourceRevision.source.name,
                "device_model": sample.device?.model as Any,
                "recording_method":
                    (sample.metadata?[HKMetadataKeyWasUserEntered] as? Bool == true)
                    ? HealthConstants.RecordingMethod.manual.rawValue
                    : HealthConstants.RecordingMethod.automatic.rawValue,
                "metadata": HealthUtilities.sanitizeMetadata(sample.metadata),
                "medication_id": conceptId(sample.medicationConceptIdentifier) as Any,
                "log_status": logStatusName(sample.logStatus),
                "schedule_type": scheduleTypeName(sample.scheduleType),
                "dose_quantity": sample.doseQuantity as Any,
                "scheduled_dose_quantity": sample.scheduledDoseQuantity as Any,
                "scheduled_date": sample.scheduledDate.map { Int($0.timeIntervalSince1970 * 1000) } as Any,
                "dose_unit": sample.unit.unitString,
            ]
        }
    }

    /// An id for a medication: the SHA-256 of its archived HKHealthConceptIdentifier, which is the
    /// same for a medication and for each of its dose events. HealthKit has no public string id, so
    /// the id relies on how HealthKit archives the identifier, which a later iOS version may change:
    /// use it to match doses to medications, not as a permanent key. Nil if archiving fails.
    @available(iOS 26.0, *)
    static func conceptId(_ identifier: HKHealthConceptIdentifier) -> String? {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: identifier, requiringSecureCoding: true)
        else {
            return nil
        }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @available(iOS 26.0, *)
    static func generalFormName(_ form: HKMedicationGeneralForm) -> String {
        switch form {
        case .capsule: return "CAPSULE"
        case .cream: return "CREAM"
        case .device: return "DEVICE"
        case .drops: return "DROPS"
        case .foam: return "FOAM"
        case .gel: return "GEL"
        case .inhaler: return "INHALER"
        case .injection: return "INJECTION"
        case .liquid: return "LIQUID"
        case .lotion: return "LOTION"
        case .ointment: return "OINTMENT"
        case .patch: return "PATCH"
        case .powder: return "POWDER"
        case .spray: return "SPRAY"
        case .suppository: return "SUPPOSITORY"
        case .tablet: return "TABLET"
        case .topical: return "TOPICAL"
        default: return "UNKNOWN"
        }
    }

    @available(iOS 26.0, *)
    static func logStatusName(_ status: HKMedicationDoseEvent.LogStatus) -> String {
        switch status {
        case .notInteracted: return "NOT_INTERACTED"
        case .notificationNotSent: return "NOTIFICATION_NOT_SENT"
        case .snoozed: return "SNOOZED"
        case .taken: return "TAKEN"
        case .skipped: return "SKIPPED"
        case .notLogged: return "NOT_LOGGED"
        @unknown default: return "UNKNOWN"
        }
    }

    @available(iOS 26.0, *)
    static func scheduleTypeName(_ type: HKMedicationDoseEvent.ScheduleType) -> String {
        switch type {
        case .asNeeded: return "AS_NEEDED"
        case .schedule: return "SCHEDULE"
        @unknown default: return "UNKNOWN"
        }
    }
    #endif
}
