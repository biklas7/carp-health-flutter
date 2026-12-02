import Flutter
import HealthKit

/// Change tracking on iOS, the counterpart of Health Connect's changes token: HealthKit's anchored
/// object queries return the samples added and the objects deleted since an anchor.
///
/// A changes token holds one anchor per data type, with the unit its values are read in, so a single
/// token tracks several types as on Android. A sample that is edited (for example a dose changed from
/// taken to skipped in the Health app) comes back as the deletion of the old sample and a new sample.
extension HealthDataReader {
    /// Replies a changes token for the 'types' (with their 'units', in the same order) whose
    /// getChanges returns only what changes after this call.
    func getChangesToken(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let arguments = call.arguments as? NSDictionary,
              let types = arguments["types"] as? [String], !types.isEmpty
        else {
            result(FlutterError(code: "INVALID_ARGUMENT", message: "Missing required types argument", details: nil))
            return
        }
        let units = arguments["units"] as? [Any] ?? []

        var entries = [ChangesToken.Entry]()
        for (index, key) in types.enumerated() {
            // A meal is read as one of its food samples, whose uuid is not the one its deletion carries.
            guard key != HealthConstants.NUTRITION, let sampleType = dataTypesDict[key] else {
                result(FlutterError(
                    code: "NOT_SUPPORTED",
                    message: "Data type \(key) is not available on this device or cannot be tracked for changes",
                    details: nil
                ))
                return
            }
            let unitKey = index < units.count ? units[index] as? String : nil
            if let unitError = incompatibleUnitError(
                sampleType, unit: unitKey.flatMap { unitDict[$0] }, dataTypeKey: key, unitKey: unitKey
            ) {
                result(unitError)
                return
            }
            entries.append(ChangesToken.Entry(key: key, unit: unitKey, anchor: nil))
        }

        // A predicate no sample matches returns no samples but the current anchor.
        let nothing = HKQuery.predicateForSamples(withStart: Date.distantFuture, end: nil, options: [])
        let group = DispatchGroup()
        let lock = NSLock()
        var failure: Error?
        for index in entries.indices {
            guard let sampleType = dataTypesDict[entries[index].key] else { continue }
            group.enter()
            let query = HKAnchoredObjectQuery(
                type: sampleType, predicate: nothing, anchor: nil, limit: HKObjectQueryNoLimit
            ) { _, _, _, anchor, error in
                lock.lock()
                if let error {
                    failure = error
                } else if let anchor {
                    entries[index].anchor = anchor
                } else {
                    // Without an anchor the token would replay the whole history.
                    failure = PluginError(message: "HealthKit returned no anchor for \(entries[index].key)")
                }
                lock.unlock()
                group.leave()
            }
            healthStore.execute(query)
        }
        group.notify(queue: .main) {
            if let failure {
                if let pluginError = failure as? PluginError {
                    result(FlutterError(code: "HEALTH_ERROR", message: pluginError.message, details: nil))
                } else {
                    result(HealthUtilities.flutterError(for: failure, operation: "creating a changes token"))
                }
                return
            }
            result(ChangesToken(entries: entries).encode())
        }
    }

    /// Replies the changes since 'changesToken': ['changes': [...], 'nextChangesToken': token,
    /// 'hasMore': bool, 'changesTokenExpired': bool], as Health Connect's getChanges. A call returns
    /// at most 'pageSize' changes over all its types (fewer for ECGs and workout routes, see
    /// pageCaps); 'hasMore' says to call again with the next token. Replies go out from HealthKit's
    /// queues, as getDataPage's do.
    /// Samples written by this app are left out unless 'includeSelf' is true; deletions carry no
    /// source, so they are always included.
    func getChanges(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let arguments = call.arguments as? NSDictionary,
              let tokenString = arguments["changesToken"] as? String
        else {
            result(FlutterError(code: "INVALID_ARGUMENT", message: "Missing required changesToken argument", details: nil))
            return
        }
        let includeSelf = (arguments["includeSelf"] as? Bool) ?? false
        let pageSize = min(
            max((arguments["pageSize"] as? NSNumber)?.intValue ?? 1000, 1), HealthDataReader.maxPageSize
        )

        // A token this version cannot read, or one for a type this device no longer has, must be replaced.
        guard let token = ChangesToken.decode(tokenString),
              token.entries.allSatisfy({ entry in
                  guard let sampleType = dataTypesDict[entry.key], entry.anchor != nil else { return false }
                  return incompatibleUnitError(
                      sampleType, unit: entry.unit.flatMap { unitDict[$0] }, dataTypeKey: entry.key, unitKey: entry.unit
                  ) == nil
              })
        else {
            result([
                "changes": [Any](),
                "nextChangesToken": tokenString,
                "hasMore": false,
                "changesTokenExpired": true,
            ] as [String: Any])
            return
        }

        let ownBundleId = Bundle.main.bundleIdentifier
        var entries = token.entries
        var changes = [[String: Any]]()
        var deletedIds = Set<String>()
        var hasMore = false
        var remaining = pageSize

        // One type after the other, so the replies keep the types' order.
        func next(_ index: Int) {
            guard index < entries.count else {
                result([
                    "changes": changes,
                    "nextChangesToken": ChangesToken(entries: entries).encode(),
                    "hasMore": hasMore,
                    "changesTokenExpired": false,
                ] as [String: Any])
                return
            }
            let entry = entries[index]
            guard let sampleType = dataTypesDict[entry.key] else {
                next(index + 1)
                return
            }
            // The page is full: this type keeps its anchor for the next call.
            guard remaining > 0 else {
                hasMore = true
                next(index + 1)
                return
            }
            let limit = min(remaining, HealthDataReader.pageCaps[entry.key] ?? HealthDataReader.maxPageSize)
            let unit = entry.unit.flatMap { unitDict[$0] }
            // Sleep stages and headache severities share one category type.
            let predicate = CategoryValues(entry.key)?.predicate
            let query = HKAnchoredObjectQuery(
                type: sampleType, predicate: predicate, anchor: entry.anchor, limit: limit
            ) { _, samplesOrNil, deletedOrNil, newAnchor, error in
                if let error, !HealthUtilities.isNoData(error) {
                    result(HealthUtilities.flutterError(for: error, operation: "getting changes"))
                    return
                }
                let samples = (samplesOrNil ?? []).filter {
                    includeSelf || $0.sourceRevision.source.bundleIdentifier != ownBundleId
                }
                let deleted = deletedOrNil ?? []
                // The limit counts samples and deleted objects together.
                let returned = (samplesOrNil?.count ?? 0) + deleted.count
                remaining -= returned
                if returned >= limit {
                    hasMore = true
                }
                self.convertSamples(
                    samples, dataTypeKey: entry.key, unit: unit, includeManualEntry: true
                ) { converted in
                    switch converted {
                    case let .success(points):
                        for point in points {
                            var change: [String: Any] = ["type": "upsert", "dataTypeKey": entry.key, "dataPoint": point]
                            if let unit = entry.unit { change["dataUnitKey"] = unit }
                            changes.append(change)
                        }
                        // Types sharing a HealthKit type report the same deletions.
                        for object in deleted where deletedIds.insert("\(object.uuid)").inserted {
                            changes.append(["type": "delete", "recordId": "\(object.uuid)"])
                        }
                        if let newAnchor {
                            entries[index].anchor = newAnchor
                        }
                        next(index + 1)
                    case let .failure(error):
                        result(HealthUtilities.flutterError(for: error, operation: "getting changes"))
                    }
                }
            }
            healthStore.execute(query)
        }
        next(0)
    }
}

/// A changes token: per data type, its key, the unit its values are read in and the anchor its
/// changes continue from, encoded as "ios1:" and base64 JSON.
struct ChangesToken {
    struct Entry {
        let key: String
        let unit: String?
        var anchor: HKQueryAnchor?
    }

    private static let prefix = "ios1:"

    let entries: [Entry]

    func encode() -> String {
        let list: [[String: Any]] = entries.map { entry in
            var map: [String: Any] = ["key": entry.key]
            if let unit = entry.unit { map["unit"] = unit }
            if let anchor = entry.anchor,
               let data = try? NSKeyedArchiver.archivedData(withRootObject: anchor, requiringSecureCoding: true)
            {
                map["anchor"] = data.base64EncodedString()
            }
            return map
        }
        let json = (try? JSONSerialization.data(withJSONObject: list)) ?? Data("[]".utf8)
        return ChangesToken.prefix + json.base64EncodedString()
    }

    /// The token [string] holds, or nil when it is malformed.
    static func decode(_ string: String) -> ChangesToken? {
        guard string.hasPrefix(prefix),
              let json = Data(base64Encoded: String(string.dropFirst(prefix.count))),
              let list = (try? JSONSerialization.jsonObject(with: json)) as? [[String: Any]],
              !list.isEmpty
        else {
            return nil
        }
        var entries = [Entry]()
        for map in list {
            guard let key = map["key"] as? String else { return nil }
            var anchor: HKQueryAnchor?
            if let encoded = map["anchor"] as? String {
                guard let data = Data(base64Encoded: encoded),
                      let decoded = try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
                else {
                    return nil
                }
                anchor = decoded
            }
            entries.append(Entry(key: key, unit: map["unit"] as? String, anchor: anchor))
        }
        return ChangesToken(entries: entries)
    }
}
