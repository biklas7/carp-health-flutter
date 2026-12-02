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
///     [getMedicationDosesChangesToken] and [getMedicationDosesChanges].
///
/// A dose changes token only returns what changes after it was made. The past
/// doses of a medication shared later come before it, so after each
/// authorization make a new token first, then read the doses again, and drop
/// the ones the app already has by their uuid.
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

  /// Creates a token for [getMedicationDosesChanges], which returns the doses
  /// added and deleted after this call.
  ///
  /// To sync from an earlier date without a gap, create the token first, then
  /// read the earlier doses with [Health.getHealthDataFromTypes], and drop the
  /// ones the app already has by uuid.
  ///
  /// Throws a [HealthException] with [HealthErrorCode.notSupported] on Android
  /// and before iOS 26.
  Future<String> getMedicationDosesChangesToken() async {
    _checkMedicationsPlatform();
    final token = await _invoke<String>(
      'getMedicationDosesChangesToken',
      null,
      dataType: HealthDataType.MEDICATION_DOSE_EVENT,
    );
    if (token == null) {
      throw HealthException(HealthDataType.MEDICATION_DOSE_EVENT, 'HealthKit returned no changes token');
    }
    return token;
  }

  /// The doses added and deleted since [changesToken], at most [Health.pageSize]
  /// per call.
  ///
  /// Keep [HealthChangesResponse.nextChangesToken] for the next call, and call
  /// again while [HealthChangesResponse.hasMore]. A dose edited in the Health
  /// app comes back as the deletion of the old dose and a new dose with a new
  /// uuid. When [HealthChangesResponse.changesTokenExpired], the token cannot be
  /// used: create a new one and read the doses again. HealthKit may drop the
  /// record of old deletions, so poll regularly.
  ///
  /// Throws a [HealthException] with [HealthErrorCode.notSupported] on Android
  /// and before iOS 26.
  Future<HealthChangesResponse> getMedicationDosesChanges({required String changesToken}) async {
    _checkMedicationsPlatform();
    if (changesToken.isEmpty) {
      throw ArgumentError('The [changesToken] must not be empty.');
    }
    final reply = await _invoke<Map<dynamic, dynamic>>('getMedicationDosesChanges', {
      'changesToken': changesToken,
      'pageSize': pageSize,
    }, dataType: HealthDataType.MEDICATION_DOSE_EVENT);
    if (reply == null) {
      throw HealthException(HealthDataType.MEDICATION_DOSE_EVENT, 'HealthKit returned no changes');
    }
    return HealthChangesResponse.fromMethodChannel(reply, sourceDeviceId: await _resolveDeviceId());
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
