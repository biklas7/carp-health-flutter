part of '../../health.dart';

/// Part of [Health]: the medications people track in the Health app, iOS 26
/// and later.
///
/// HealthKit lets apps read medications and their doses but not write them,
/// and access is per medication:
///
///  1. [requestMedicationsAuthorization] shows a sheet where the person picks
///     the medications the app may read.
///  2. [getMedications] lists those medications.
///  3. Their doses are [HealthDataType.MEDICATION_DOSE_EVENT] data points, read
///     with [Health.getHealthDataFromTypes] or tracked with
///     [Health.getChangesToken] and [Health.getChanges].
///
/// A changes token only returns what changes after it was made. The past doses
/// of a medication shared later come before it, so after each authorization
/// make a new token first, then read the doses again, and drop the ones the
/// app already has by their uuid.
///
/// Health Connect has no medications, so on Android [isMedicationsAvailable]
/// is false and the other methods throw a [HealthException] with
/// [HealthErrorCode.notSupported].
// ignore: library_private_types_in_public_api
mixin HealthMedications on _HealthReadSupport {
  /// Whether medications can be read on this device: iOS 26 or later.
  Future<bool> isMedicationsAvailable() async {
    if (platformType != HealthPlatformType.appleHealth) return false;
    return await _invoke<bool>('isMedicationsAvailable', null) ?? false;
  }

  /// Shows the sheet where the person picks the medications the app may read.
  /// Returns true once they confirm it and false if they cancel it. HealthKit
  /// shows the sheet every time this is called, so only call it when the person
  /// asks to share medications.
  ///
  /// The result does not tell which medications were shared: read them with
  /// [getMedications]. Throws a [HealthException] with
  /// [HealthErrorCode.notSupported] on Android and before iOS 26.
  Future<bool> requestMedicationsAuthorization() async {
    _checkMedicationsPlatform();
    return await _invoke<bool>('requestMedicationsAuthorization', null) ?? false;
  }

  /// The medications the person shared with the app, archived ones included
  /// unless [includeArchived] is false.
  ///
  /// Throws a [HealthException] with [HealthErrorCode.notSupported] on Android
  /// and before iOS 26.
  Future<List<HealthMedication>> getMedications({bool includeArchived = true}) async {
    _checkMedicationsPlatform();
    final reply = await _invoke<List<dynamic>>('getMedications', {'includeArchived': includeArchived});
    return (reply ?? const []).whereType<Map<dynamic, dynamic>>().map(HealthMedication.fromMethodChannel).toList();
  }

  void _checkMedicationsPlatform() {
    if (platformType != HealthPlatformType.appleHealth) {
      throw HealthException(
        HealthDataType.MEDICATION_DOSE_EVENT,
        'Medications are only available on iOS',
        errorCode: HealthErrorCode.notSupported,
      );
    }
  }
}
