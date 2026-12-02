part of '../../health.dart';

/// Part of [Health]: tracking the changes in Health Connect or HealthKit with
/// a changes token.
// ignore: library_private_types_in_public_api
mixin HealthChangeTracking on _HealthReadSupport {
  /// Create a changes token for the provided [types]: [getChanges] returns
  /// what changes after this call.
  ///
  /// On Android this is a Health Connect changes token. On iOS it holds a
  /// HealthKit anchor per type, and the values of a type are read in its
  /// default unit ([dataTypeToUnit]). Throws a [HealthPlatformException] if
  /// Health Connect or HealthKit reports an error, for example
  /// [HealthErrorCode.rateLimitExceeded] when the Health Connect API quota is
  /// used up, or [HealthErrorCode.notSupported] for a type this device does not
  /// have or that cannot be tracked on iOS: a characteristic, or [HealthDataType.NUTRITION].
  ///
  /// The token only covers what changes after this call. To sync from an
  /// earlier date without a gap, make the token first, then read the earlier
  /// data, and drop what the app already has by uuid. Returns null only if the
  /// platform replies without a token.
  Future<String?> getChangesToken({required List<HealthDataType> types}) async {
    await _checkIfHealthConnectAvailableOnAndroid();
    if (types.isEmpty) {
      throw ArgumentError('The list of [types] must not be empty.');
    }

    final normalizedTypes = _normalizeTypesForChanges(types);
    if (normalizedTypes.isEmpty) {
      throw ArgumentError('No supported types supplied for change token creation.');
    }

    for (final type in normalizedTypes) {
      await _checkIfDataTypeAvailableOnDevice(type);
      if (!isDataTypeAvailable(type)) {
        throw HealthException(type, 'Not available on platform $platformType', errorCode: HealthErrorCode.notSupported);
      }
    }

    return _invoke<String>('getChangesToken', {
      'types': normalizedTypes.map((type) => type.name).toList(),
      if (platformType == HealthPlatformType.appleHealth)
        'units': normalizedTypes.map((type) => dataTypeToUnit[type]?.name).toList(),
    });
  }

  /// Fetch the next page of changes for a previously created token.
  ///
  /// Throws a [HealthPlatformException] if Health Connect or HealthKit reports
  /// an error, for example [HealthErrorCode.rateLimitExceeded] when the Health
  /// Connect API quota is used up; try again later with the same token.
  ///
  /// On iOS, each type returns at most [Health.pageSize] changes per call, and
  /// [HealthChangesResponse.hasMore] says to call again with
  /// [HealthChangesResponse.nextChangesToken]. A sample edited in HealthKit
  /// comes back as the deletion of the old sample and an upsert of the new
  /// one, which has a new uuid. With [includeSelf] false, samples this app
  /// wrote are left out; deletions are always included, since HealthKit does
  /// not say which app wrote a deleted sample. On iOS a token only returns
  /// data that was readable when it was made or that is added later: after
  /// read access is granted for more data, read it again and make a new token.
  /// HealthKit may also drop the record of old deletions, so poll regularly.
  /// Types that share one HealthKit type, such as the sleep stages or the
  /// headache severities, also report the deletions of each other's samples,
  /// as a deletion does not say which of them it was.
  ///
  /// Returns null only if the platform replies without a response.
  ///
  /// [HealthChangesResponse.changesTokenExpired] means the token can no longer
  /// be used: read the data since your last sync (for example with
  /// [Health.getHealthDataPages]) and create a new token. This is also returned
  /// when Health Connect cannot return the pending changes because they are too
  /// large ("Too many records in the cursor"), so poll often enough to keep the
  /// batches small.
  Future<HealthChangesResponse?> getChanges({required String changesToken, bool includeSelf = false}) async {
    final mode = isolateMode;
    await _checkIfHealthConnectAvailableOnAndroid();
    if (changesToken.isEmpty) {
      throw ArgumentError('The [changesToken] must not be empty.');
    }

    try {
      return await _invokeAndParse(
        'getChanges',
        {
          'changesToken': changesToken,
          'includeSelf': includeSelf,
          if (platformType == HealthPlatformType.appleHealth) 'pageSize': pageSize,
        },
        _parseChanges,
        _ParseRequest(null, null, await _resolveDeviceId()),
        mode,
      );
    } on HealthPlatformException catch (e) {
      if (e.errorCode != HealthErrorCode.dataTooLarge) rethrow;
      debugPrint('$runtimeType - Exception in getChanges(): $e');
      // Retrying the same token would fail the same way.
      return HealthChangesResponse(
        changes: const [],
        nextChangesToken: changesToken,
        hasMore: false,
        changesTokenExpired: true,
      );
    }
  }

  List<HealthDataType> _normalizeTypesForChanges(List<HealthDataType> types) {
    final normalized = List<HealthDataType>.from(types, growable: true);
    // HealthKit stores BMI, so only Health Connect derives it from weight and height.
    if (platformType == HealthPlatformType.appleHealth) return normalized.toSet().toList();

    final bmiIndex = normalized.indexOf(HealthDataType.BODY_MASS_INDEX);
    if (bmiIndex != -1) {
      normalized.removeAt(bmiIndex);
      if (!normalized.contains(HealthDataType.WEIGHT)) {
        normalized.add(HealthDataType.WEIGHT);
      }
      if (!normalized.contains(HealthDataType.HEIGHT)) {
        normalized.add(HealthDataType.HEIGHT);
      }
    }

    if (normalized.contains(HealthDataType.WORKOUT_ROUTE) && !normalized.contains(HealthDataType.WORKOUT)) {
      normalized.add(HealthDataType.WORKOUT);
    }

    return normalized.toSet().toList();
  }
}
