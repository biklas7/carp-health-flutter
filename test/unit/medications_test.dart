import 'package:flutter_test/flutter_test.dart';
import 'package:health/health.dart';

import '../support/health_on_ios.dart';
import '../support/health_test_context.dart';

/// A dose event as the iOS side of the plugin sends it.
Map<String, dynamic> doseEventPoint({
  String uuid = 'dose-1',
  String logStatus = 'TAKEN',
  String scheduleType = 'SCHEDULE',
  double? doseQuantity = 1,
  int? scheduledDate = 1764678900000,
}) => {
  'uuid': uuid,
  'value': doseQuantity ?? 0,
  'date_from': 1764679192000,
  'date_to': 1764679192000,
  'source_id': 'com.apple.Health.Medications',
  'source_name': 'Health',
  'recording_method': 2,
  'metadata': {'HKMetadataKeySyncIdentifier': 'medication|0|UUID|abc'},
  'medication_id': 'c0ffee',
  'log_status': logStatus,
  'schedule_type': scheduleType,
  'dose_quantity': doseQuantity,
  'scheduled_dose_quantity': 1.0,
  'scheduled_date': scheduledDate,
  'dose_unit': 'count',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HealthTestContext ctx;

  setUp(() async {
    ctx = HealthTestContext();
    await ctx.setUp();
  });

  tearDown(() async {
    await ctx.tearDown();
  });

  group('MedicationDoseEventHealthValue', () {
    test('parses a dose event data point', () {
      final point = HealthDataPoint.fromHealthDataPoint(HealthDataType.MEDICATION_DOSE_EVENT, doseEventPoint(), null);

      expect(point.unit, HealthDataUnit.COUNT);
      expect(point.uuid, 'dose-1');
      final value = point.value as MedicationDoseEventHealthValue;
      expect(value.medicationId, 'c0ffee');
      expect(value.logStatus, MedicationDoseLogStatus.TAKEN);
      expect(value.scheduleType, MedicationDoseScheduleType.SCHEDULE);
      expect(value.doseQuantity, 1.0);
      expect(value.scheduledDoseQuantity, 1.0);
      expect(value.scheduledDate, DateTime.fromMillisecondsSinceEpoch(1764678900000));
      expect(value.doseUnit, 'count');
    });

    test('parses an as-needed dose without schedule, and unknown statuses', () {
      final point = HealthDataPoint.fromHealthDataPoint(
        HealthDataType.MEDICATION_DOSE_EVENT,
        doseEventPoint(logStatus: 'SOMETHING_NEW', scheduleType: 'AS_NEEDED', doseQuantity: null, scheduledDate: null),
        null,
      );

      final value = point.value as MedicationDoseEventHealthValue;
      expect(value.logStatus, MedicationDoseLogStatus.UNKNOWN);
      expect(value.scheduleType, MedicationDoseScheduleType.AS_NEEDED);
      expect(value.doseQuantity, isNull);
      expect(value.scheduledDate, isNull);
    });

    test('json from a newer version with unknown values falls back to UNKNOWN', () {
      final point = HealthDataPoint.fromHealthDataPoint(HealthDataType.MEDICATION_DOSE_EVENT, doseEventPoint(), null);
      final json = point.value.toJson()
        ..['logStatus'] = 'SOMETHING_NEW'
        ..['scheduleType'] = 'SOMETHING_NEW';

      final value = MedicationDoseEventHealthValue.fromJson(json);

      expect(value.logStatus, MedicationDoseLogStatus.UNKNOWN);
      expect(value.scheduleType, MedicationDoseScheduleType.UNKNOWN);
    });

    test('round-trips through json', () {
      final point = HealthDataPoint.fromHealthDataPoint(HealthDataType.MEDICATION_DOSE_EVENT, doseEventPoint(), null);

      expect(HealthDataPoint.fromJson(point.toJson()), point);
    });
  });

  group('Medications', () {
    test('getMedications parses medications', () async {
      final health = HealthOnIOS();
      ctx.channel.when('getMedications', [
        {
          'id': 'c0ffee',
          'display_text': 'Ozempic',
          'nickname': 'Ozzy',
          'general_form': 'INJECTION',
          'is_archived': false,
          'has_schedule': true,
          'codings': [
            {'system': 'http://www.nlm.nih.gov/research/umls/rxnorm', 'version': null, 'code': '1991302'},
          ],
        },
        {
          'id': 'beef',
          'display_text': 'Metformin',
          'general_form': 'SOMETHING_NEW',
          'is_archived': true,
          'has_schedule': false,
          'codings': <Object>[],
        },
      ]);

      final medications = await health.getMedications(includeArchived: false);

      expect(ctx.channel.lastCallFor('getMedications')!.arguments, {'includeArchived': false});
      expect(medications, hasLength(2));
      expect(medications[0].id, 'c0ffee');
      expect(medications[0].name, 'Ozzy');
      expect(medications[0].generalForm, MedicationGeneralForm.INJECTION);
      expect(medications[0].codings.single.code, '1991302');
      expect(medications[1].name, 'Metformin');
      expect(medications[1].generalForm, MedicationGeneralForm.UNKNOWN);
      expect(medications[1].isArchived, isTrue);
      expect(
        HealthMedication.fromJson(medications[0].toJson()..['generalForm'] = 'SOMETHING_NEW').generalForm,
        MedicationGeneralForm.UNKNOWN,
      );
      expect(HealthMedication.fromJson(medications[0].toJson()), medications[0]);
    });

    test('requestMedicationsAuthorization calls the platform on iOS', () async {
      final health = HealthOnIOS();
      ctx.channel.when('requestMedicationsAuthorization', true);

      expect(await health.requestMedicationsAuthorization(), isTrue);
      expect(ctx.channel.callsFor('requestMedicationsAuthorization'), hasLength(1));
    });

    test('isMedicationsAvailable asks the platform on iOS', () async {
      final health = HealthOnIOS();
      ctx.channel.when('isMedicationsAvailable', true);

      expect(await health.isMedicationsAvailable(), isTrue);
    });

    test('medications are not available on Android, without a platform call', () async {
      expect(await ctx.health.isMedicationsAvailable(), isFalse);
      expect(
        () => ctx.health.getMedications(),
        throwsA(isA<HealthException>().having((e) => e.errorCode, 'errorCode', HealthErrorCode.notSupported)),
      );
      expect(
        () => ctx.health.requestMedicationsAuthorization(),
        throwsA(isA<HealthException>().having((e) => e.errorCode, 'errorCode', HealthErrorCode.notSupported)),
      );
      expect(ctx.channel.calls, isEmpty);
    });

    test('write access to dose events is rejected before reaching HealthKit', () async {
      final health = HealthOnIOS();

      expect(
        () => health.requestAuthorization(
          [HealthDataType.MEDICATION_DOSE_EVENT],
          permissions: [HealthDataAccess.READ_WRITE],
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(ctx.channel.callsFor('requestAuthorization'), isEmpty);
    });
  });

  group('Changes on iOS', () {
    test('getChangesToken sends the default unit of each type', () async {
      final health = HealthOnIOS();
      ctx.channel.when('getChangesToken', 'ios1:token');

      final token = await health.getChangesToken(
        types: [HealthDataType.MEDICATION_DOSE_EVENT, HealthDataType.BLOOD_GLUCOSE, HealthDataType.BODY_MASS_INDEX],
      );

      expect(token, 'ios1:token');
      final args = Map<String, dynamic>.from(ctx.channel.lastCallFor('getChangesToken')!.arguments as Map);
      // HealthKit stores BMI, so it is not replaced by weight and height as on Android.
      expect(args['types'], ['MEDICATION_DOSE_EVENT', 'BLOOD_GLUCOSE', 'BODY_MASS_INDEX']);
      expect(args['units'], ['COUNT', 'MILLIGRAM_PER_DECILITER', 'NO_UNIT']);
    });

    test('getChanges sends the page size and parses dose upserts and deletions', () async {
      final health = HealthOnIOS()..pageSize = 500;
      ctx.channel.when('getChanges', {
        'changes': [
          {
            'type': 'upsert',
            'dataTypeKey': 'MEDICATION_DOSE_EVENT',
            'dataUnitKey': 'COUNT',
            'dataPoint': doseEventPoint(uuid: 'dose-2'),
          },
          {
            'type': 'upsert',
            'dataTypeKey': 'BLOOD_GLUCOSE',
            'dataUnitKey': 'MILLIMOLES_PER_LITER',
            'dataPoint': {
              'uuid': 'glucose-1',
              'value': 5.5,
              'date_from': 1764679192000,
              'date_to': 1764679192000,
              'source_id': 'app',
              'source_name': 'App',
            },
          },
          {'type': 'delete', 'recordId': 'dose-1'},
        ],
        'nextChangesToken': 'ios1:next',
        'hasMore': false,
        'changesTokenExpired': false,
      });

      final response = await health.getChanges(changesToken: 'ios1:token');

      final args = Map<String, dynamic>.from(ctx.channel.lastCallFor('getChanges')!.arguments as Map);
      expect(args, {'changesToken': 'ios1:token', 'includeSelf': false, 'pageSize': 500});
      expect(response!.nextChangesToken, 'ios1:next');
      expect(response.deletedRecordIds, ['dose-1']);
      // The unit iOS read the values in, not today's default unit of the type.
      expect(response.upsertedDataPoints.last.unit, HealthDataUnit.MILLIMOLES_PER_LITER);
      final dose = response.upsertedDataPoints.first;
      expect(dose.type, HealthDataType.MEDICATION_DOSE_EVENT);
      expect((dose.value as MedicationDoseEventHealthValue).logStatus, MedicationDoseLogStatus.TAKEN);
    });
  });
}
