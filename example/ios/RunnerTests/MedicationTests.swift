import Flutter
import HealthKit
import XCTest

@testable import health

/// Medication dose events, which HealthKit lets apps read per medication only, and the changes token
/// of iOS change tracking.
class MedicationTests: XCTestCase {
  private let plugin: HealthPlugin = {
    let plugin = HealthPlugin()
    plugin.initializeTypes()
    return plugin
  }()

  private var operations: HealthDataOperations {
    HealthDataOperations(
      healthStore: HKHealthStore(), dataTypesDict: plugin.dataTypesDict,
      characteristicsTypesDict: plugin.characteristicsTypesDict, nutritionList: plugin.nutritionList
    )
  }

  private func call(_ method: String, _ types: [String], _ permissions: [Int]) -> FlutterMethodCall {
    FlutterMethodCall(methodName: method, arguments: ["types": types, "permissions": permissions])
  }

  func testDoseEventsAreRegisteredFromIOS26() {
    if #available(iOS 26.0, *) {
      XCTAssertEqual(plugin.dataTypesDict["MEDICATION_DOSE_EVENT"], HKObjectType.medicationDoseEventType())
    } else {
      XCTAssertNil(plugin.dataTypesDict["MEDICATION_DOSE_EVENT"])
    }
  }

  /// HealthKit raises an exception for read or write access to dose events with requestAuthorization.
  func testAuthorizationLeavesDoseEventsOut() throws {
    for access in [0, 1, 2] {
      let types = try operations.authorizationTypes(
        call: call("requestAuthorization", ["MEDICATION_DOSE_EVENT", "STEPS"], [access, access])
      )
      let steps = HKQuantityType.quantityType(forIdentifier: .stepCount)!
      XCTAssertEqual(types.read, access == 1 ? [] : [steps])
      XCTAssertEqual(types.toShare, access == 0 ? [] : [steps])
    }
  }

  func testDoseEventPermissionsAreUnknownToReadAndNeverToWrite() throws {
    var replies = [Any?]()
    for access in [0, 1] {
      try operations.hasPermissions(
        call: call("hasPermissions", ["MEDICATION_DOSE_EVENT"], [access]), result: { replies.append($0) }
      )
    }
    XCTAssertNil(replies[0] as? Bool)
    XCTAssertEqual(replies[1] as? Bool, false)
  }

  func testChangesTokenRoundTrips() throws {
    let token = ChangesToken(entries: [
      .init(key: "STEPS", unit: "COUNT", anchor: HKQueryAnchor(fromValue: 42)),
      .init(key: "SLEEP_DEEP", unit: nil, anchor: HKQueryAnchor(fromValue: 7)),
    ])

    let encoded = token.encode()
    XCTAssertTrue(encoded.hasPrefix("ios1:"))
    let decoded = try XCTUnwrap(ChangesToken.decode(encoded))

    XCTAssertEqual(decoded.entries.map(\.key), ["STEPS", "SLEEP_DEEP"])
    XCTAssertEqual(decoded.entries.map(\.unit), ["COUNT", nil])
    XCTAssertEqual(decoded.entries.compactMap(\.anchor), [HKQueryAnchor(fromValue: 42), HKQueryAnchor(fromValue: 7)])
  }

  func testMalformedChangesTokensAreRejected() {
    let malformed = [
      "", "token-from-android", "ios1:", "ios1:not-base64!",
      "ios1:" + Data("{}".utf8).base64EncodedString(),
      "ios1:" + Data("[]".utf8).base64EncodedString(),
      "ios1:" + Data(#"[{"unit":"COUNT"}]"#.utf8).base64EncodedString(),
      "ios1:" + Data(#"[{"key":"STEPS","anchor":"bm90IGFuIGFuY2hvcg=="}]"#.utf8).base64EncodedString(),
    ]
    for token in malformed {
      XCTAssertNil(ChangesToken.decode(token), token)
    }
  }

  /// A token that cannot be read is reported as expired, with the token sent back, as on Android.
  func testGetChangesReportsAnUnreadableTokenAsExpired() {
    let reader = HealthDataReader(
      healthStore: HKHealthStore(), dataTypesDict: plugin.dataTypesDict,
      dataQuantityTypesDict: plugin.dataQuantityTypesDict, unitDict: plugin.unitDict,
      workoutActivityTypeMap: plugin.workoutActivityTypeMap, characteristicsTypesDict: plugin.characteristicsTypesDict
    )
    // STEPS read in a unit that cannot express it would crash HealthKit, so the token is refused.
    let wrongUnit = ChangesToken(entries: [.init(key: "STEPS", unit: "KILOGRAM", anchor: HKQueryAnchor(fromValue: 1))])
    for token in ["garbage", wrongUnit.encode()] {
      var reply: [String: Any]?
      reader.getChanges(
        call: FlutterMethodCall(methodName: "getChanges", arguments: ["changesToken": token]),
        result: { reply = $0 as? [String: Any] }
      )
      XCTAssertEqual(reply?["changesTokenExpired"] as? Bool, true, token)
      XCTAssertEqual(reply?["nextChangesToken"] as? String, token)
      XCTAssertEqual((reply?["changes"] as? [Any])?.count, 0)
    }
  }

  func testNutritionCannotBeTrackedForChanges() {
    let reader = HealthDataReader(
      healthStore: HKHealthStore(), dataTypesDict: plugin.dataTypesDict,
      dataQuantityTypesDict: plugin.dataQuantityTypesDict, unitDict: plugin.unitDict,
      workoutActivityTypeMap: plugin.workoutActivityTypeMap, characteristicsTypesDict: plugin.characteristicsTypesDict
    )
    var reply: Any?
    reader.getChangesToken(
      call: FlutterMethodCall(methodName: "getChangesToken", arguments: ["types": ["NUTRITION"], "units": ["NO_UNIT"]]),
      result: { reply = $0 }
    )
    XCTAssertEqual((reply as? FlutterError)?.code, "NOT_SUPPORTED")
  }
}
