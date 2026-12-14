// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'package:firebase_admin_sdk/auth.dart';
import 'package:googleapis/identitytoolkit/v1.dart' as auth1;
import 'package:test/test.dart';

void main() {
  group('UserMetadata', () {
    test('fromResponse with all fields', () {
      final now = DateTime.now().toUtc();

      final metadata = UserMetadata.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          createdAt: '0',
          lastLoginAt: '0',
          lastRefreshAt: now.toIso8601String(),
        ),
      );

      expect(metadata.creationTime, DateTime.fromMillisecondsSinceEpoch(0));
      expect(metadata.lastSignInTime, DateTime.fromMillisecondsSinceEpoch(0));
      expect(metadata.lastRefreshTime, now);
    });

    test('fromResponse with null lastLoginAt', () {
      final now = DateTime.now().toUtc();

      final metadata = UserMetadata.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          createdAt: '1000',
          lastRefreshAt: now.toIso8601String(),
        ),
      );

      expect(metadata.creationTime, DateTime.fromMillisecondsSinceEpoch(1000));
      expect(metadata.lastSignInTime, isNull);
      expect(metadata.lastRefreshTime, now);
    });

    test('fromResponse with null lastRefreshAt', () {
      final metadata = UserMetadata.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          createdAt: '2000',
          lastLoginAt: '3000',
        ),
      );

      expect(metadata.creationTime, DateTime.fromMillisecondsSinceEpoch(2000));
      expect(
        metadata.lastSignInTime,
        DateTime.fromMillisecondsSinceEpoch(3000),
      );
      expect(metadata.lastRefreshTime, isNull);
    });

    test('toJson serialization', () {
      final now = DateTime.utc(2026, 4, 14, 18, 41, 23);

      final metadata = UserMetadata.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          createdAt: '0',
          lastLoginAt: '0',
          lastRefreshAt: now.toIso8601String(),
        ),
      );

      final json = metadata.toJson();
      expect(json, {
        'creationTime': 'Thu, 01 Jan 1970 00:00:00 GMT',
        'lastSignInTime': 'Thu, 01 Jan 1970 00:00:00 GMT',
        'lastRefreshTime': 'Tue, 14 Apr 2026 18:41:23 GMT',
      });
    });

    test('toJson with null values', () {
      final metadata = UserMetadata.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(createdAt: '1000'),
      );

      final json = metadata.toJson();
      expect(json['creationTime'], isNotNull);
      expect(json['lastSignInTime'], isNull);
      expect(json['lastRefreshTime'], isNull);
    });
  });

  group('UserInfo', () {
    test('fromResponse with all fields', () {
      final userInfo = UserInfo.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1ProviderUserInfo(
          rawId: 'provider-uid-123',
          providerId: 'google.com',
          displayName: 'John Doe',
          email: 'john@example.com',
          phoneNumber: '+1234567890',
          photoUrl: 'https://example.com/photo.jpg',
        ),
      );

      expect(userInfo.uid, 'provider-uid-123');
      expect(userInfo.providerId, 'google.com');
      expect(userInfo.displayName, 'John Doe');
      expect(userInfo.email, 'john@example.com');
      expect(userInfo.phoneNumber, '+1234567890');
      expect(userInfo.photoUrl, 'https://example.com/photo.jpg');
    });

    test('fromResponse with minimal fields', () {
      final userInfo = UserInfo.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1ProviderUserInfo(
          rawId: 'uid',
          providerId: 'password',
        ),
      );

      expect(userInfo.uid, 'uid');
      expect(userInfo.providerId, 'password');
      expect(userInfo.displayName, isNull);
      expect(userInfo.email, isNull);
      expect(userInfo.phoneNumber, isNull);
      expect(userInfo.photoUrl, isNull);
    });

    test('toJson serialization', () {
      final userInfo = UserInfo.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1ProviderUserInfo(
          rawId: 'uid-123',
          providerId: 'facebook.com',
          displayName: 'Test User',
          email: 'test@fb.com',
        ),
      );

      final json = userInfo.toJson();
      expect(json['uid'], 'uid-123');
      expect(json['providerId'], 'facebook.com');
      expect(json['displayName'], 'Test User');
      expect(json['email'], 'test@fb.com');
      expect(json['phoneNumber'], isNull);
      expect(json['photoUrl'], isNull);
    });
  });

  group('PhoneMultiFactorInfo', () {
    test('fromResponse with all fields', () {
      final mfaInfo = PhoneMultiFactorInfo.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'mfa-123',
          displayName: 'My Phone',
          phoneInfo: '+15555551234',
          enrolledAt: '2009-02-13T23:31:30Z',
        ),
      );

      expect(mfaInfo.uid, 'mfa-123');
      expect(mfaInfo.displayName, 'My Phone');
      expect(mfaInfo.phoneNumber, '+15555551234');
      expect(mfaInfo.factorId, MultiFactorId.phone);
      expect(mfaInfo.enrollmentTime, DateTime.utc(2009, 2, 13, 23, 31, 30));
    });

    test('fromResponse throws when mfaEnrollmentId is missing', () {
      expect(
        () => PhoneMultiFactorInfo.fromResponse(
          auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
            phoneInfo: '+15555551234',
          ),
        ),
        throwsA(isA<FirebaseAuthAdminException>()),
      );
    });

    test('toJson includes phoneNumber', () {
      final mfaInfo = PhoneMultiFactorInfo.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'mfa-456',
          displayName: 'Work Phone',
          phoneInfo: '+19876543210',
          enrolledAt: '2001-09-09T01:46:40Z',
        ),
      );

      final json = mfaInfo.toJson();
      expect(json['uid'], 'mfa-456');
      expect(json['displayName'], 'Work Phone');
      expect(json['phoneNumber'], '+19876543210');
      expect(json['factorId'], 'phone');
      expect(json['enrollmentTime'], 'Sun, 09 Sep 2001 01:46:40 GMT');
    });
  });

  group('TotpInfo', () {
    test('can be instantiated', () {
      final totpInfo = TotpInfo();
      expect(totpInfo, isNotNull);
      expect(totpInfo, isA<TotpInfo>());
    });
  });

  group('TotpMultiFactorInfo', () {
    test('fromResponse with all fields', () {
      final mfaInfo = TotpMultiFactorInfo.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'totp-123',
          displayName: 'My Authenticator',
          totpInfo: auth1.GoogleCloudIdentitytoolkitV1TotpInfo(),
          enrolledAt: '2009-02-13T23:31:30Z',
        ),
      );

      expect(mfaInfo.uid, 'totp-123');
      expect(mfaInfo.displayName, 'My Authenticator');
      expect(mfaInfo.totpInfo, isA<TotpInfo>());
      expect(mfaInfo.factorId, MultiFactorId.totp);
      expect(mfaInfo.enrollmentTime, DateTime.utc(2009, 2, 13, 23, 31, 30));
    });

    test('fromResponse with minimal fields', () {
      final mfaInfo = TotpMultiFactorInfo.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'totp-456',
          totpInfo: auth1.GoogleCloudIdentitytoolkitV1TotpInfo(),
          enrolledAt: '2001-09-09T01:46:40Z',
        ),
      );

      expect(mfaInfo.uid, 'totp-456');
      expect(mfaInfo.displayName, isNull);
      expect(mfaInfo.totpInfo, isNotNull);
      expect(mfaInfo.factorId, MultiFactorId.totp);
    });

    test('fromResponse throws when mfaEnrollmentId is missing', () {
      expect(
        () => TotpMultiFactorInfo.fromResponse(
          auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
            totpInfo: auth1.GoogleCloudIdentitytoolkitV1TotpInfo(),
          ),
        ),
        throwsA(isA<FirebaseAuthAdminException>()),
      );
    });

    test('toJson includes totpInfo', () {
      final mfaInfo = TotpMultiFactorInfo.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'totp-789',
          displayName: 'Work Authenticator',
          totpInfo: auth1.GoogleCloudIdentitytoolkitV1TotpInfo(),
          enrolledAt: '2033-05-18T03:33:20Z',
        ),
      );

      final json = mfaInfo.toJson();
      expect(json['uid'], 'totp-789');
      expect(json['displayName'], 'Work Authenticator');
      expect(json['totpInfo'], isA<Map<String, dynamic>>());
      expect(json['factorId'], 'totp');
      expect(json['enrollmentTime'], 'Wed, 18 May 2033 03:33:20 GMT');
    });
  });

  group('MultiFactorInfo.initMultiFactorInfo', () {
    test('returns PhoneMultiFactorInfo when phoneInfo is present', () {
      final mfaInfo = MultiFactorInfo.initMultiFactorInfo(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'phone-1',
          phoneInfo: '+15555555555',
          enrolledAt: '2024-01-01T00:00:00.123456Z',
        ),
      );

      expect(mfaInfo, isA<PhoneMultiFactorInfo>());
      expect(mfaInfo?.factorId, MultiFactorId.phone);
    });

    test('returns TotpMultiFactorInfo when totpInfo is present', () {
      final mfaInfo = MultiFactorInfo.initMultiFactorInfo(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'totp-1',
          totpInfo: auth1.GoogleCloudIdentitytoolkitV1TotpInfo(),
          enrolledAt: '2024-01-01T00:00:00.123456Z',
        ),
      );

      expect(mfaInfo, isA<TotpMultiFactorInfo>());
      expect(mfaInfo?.factorId, MultiFactorId.totp);
    });

    test('prefers phoneInfo over totpInfo when both are present', () {
      final mfaInfo = MultiFactorInfo.initMultiFactorInfo(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'both-1',
          phoneInfo: '+15555555555',
          totpInfo: auth1.GoogleCloudIdentitytoolkitV1TotpInfo(),
          enrolledAt: '2024-01-01T00:00:00.123456Z',
        ),
      );

      expect(mfaInfo, isA<PhoneMultiFactorInfo>());
      expect(mfaInfo?.factorId, MultiFactorId.phone);
    });

    test('keeps a factor whose enrolledAt is an RFC 3339 timestamp', () {
      // The format Identity Toolkit returns for accounts:lookup.
      final mfaInfo = MultiFactorInfo.initMultiFactorInfo(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'phone-2',
          phoneInfo: '+15555555555',
          enrolledAt: '2026-12-05T18:22:34.392Z',
        ),
      );

      expect(mfaInfo, isA<PhoneMultiFactorInfo>());
      expect(
        mfaInfo?.enrollmentTime,
        DateTime.utc(2026, 12, 5, 18, 22, 34, 392),
      );
    });

    test('converts an enrolledAt without a time zone to UTC', () {
      final factor = MultiFactorInfo.initMultiFactorInfo(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'phone-4',
          phoneInfo: '+15555555555',
          enrolledAt: '2024-01-02T03:04:05',
        ),
      );

      expect(factor?.enrollmentTime, DateTime(2024, 1, 2, 3, 4, 5).toUtc());
    });

    test('keeps a factor whose enrolledAt cannot be parsed', () {
      final mfaInfo = MultiFactorInfo.initMultiFactorInfo(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'phone-3',
          phoneInfo: '+15555555555',
          enrolledAt: 'not a timestamp',
        ),
      );

      expect(mfaInfo, isA<PhoneMultiFactorInfo>());
      expect(mfaInfo?.enrollmentTime, isNull);
    });

    test('returns null when neither phoneInfo nor totpInfo is present', () {
      final mfaInfo = MultiFactorInfo.initMultiFactorInfo(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          mfaEnrollmentId: 'unknown-1',
          enrolledAt: '2024-01-01T00:00:00.123456Z',
        ),
      );

      expect(mfaInfo, isNull);
    });

    test('returns null and ignores errors', () {
      // Test that errors are caught and null is returned
      final mfaInfo = MultiFactorInfo.initMultiFactorInfo(
        auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
          // Missing mfaEnrollmentId will cause error
          phoneInfo: '+15555555555',
          enrolledAt: '2024-01-01T00:00:00.123456Z',
        ),
      );

      expect(mfaInfo, isNull);
    });
  });

  group('MultiFactorSettings', () {
    test('fromResponse with enrolled factors', () {
      final settings = MultiFactorSettings.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          mfaInfo: [
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'factor-1',
              phoneInfo: '+11111111111',
              enrolledAt: '2024-01-01T00:00:00.123456Z',
            ),
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'factor-2',
              phoneInfo: '+12222222222',
              enrolledAt: '1970-01-01T00:00:02Z',
            ),
          ],
        ),
      );

      expect(settings.enrolledFactors, hasLength(2));
      expect(settings.enrolledFactors[0].uid, 'factor-1');
      expect(settings.enrolledFactors[1].uid, 'factor-2');
    });

    test('fromResponse with no enrolled factors', () {
      final settings = MultiFactorSettings.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(mfaInfo: []),
      );

      expect(settings.enrolledFactors, isEmpty);
    });

    test('fromResponse with null mfaInfo', () {
      final settings = MultiFactorSettings.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(),
      );

      expect(settings.enrolledFactors, isEmpty);
    });

    test('toJson serialization', () {
      final settings = MultiFactorSettings.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          mfaInfo: [
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'mfa-1',
              phoneInfo: '+15555555555',
              enrolledAt: '1970-01-01T00:00:05Z',
            ),
          ],
        ),
      );

      final json = settings.toJson();
      expect(json['enrolledFactors'], isList);
      expect(json['enrolledFactors'], hasLength(1));
      final enrolledFactors = json['enrolledFactors']! as List;
      expect((enrolledFactors[0] as Map<String, dynamic>)['uid'], 'mfa-1');
    });

    test('fromResponse with TOTP enrolled factors', () {
      final settings = MultiFactorSettings.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          mfaInfo: [
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'totp-factor-1',
              totpInfo: auth1.GoogleCloudIdentitytoolkitV1TotpInfo(),
              displayName: 'Google Authenticator',
              enrolledAt: '2024-01-01T00:00:00.123456Z',
            ),
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'totp-factor-2',
              totpInfo: auth1.GoogleCloudIdentitytoolkitV1TotpInfo(),
              displayName: 'Authy',
              enrolledAt: '1970-01-01T00:00:02Z',
            ),
          ],
        ),
      );

      expect(settings.enrolledFactors, hasLength(2));
      expect(settings.enrolledFactors[0], isA<TotpMultiFactorInfo>());
      expect(settings.enrolledFactors[0].uid, 'totp-factor-1');
      expect(settings.enrolledFactors[1], isA<TotpMultiFactorInfo>());
      expect(settings.enrolledFactors[1].uid, 'totp-factor-2');
    });

    test('fromResponse with mixed phone and TOTP factors', () {
      final settings = MultiFactorSettings.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          mfaInfo: [
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'phone-1',
              phoneInfo: '+15555555555',
              enrolledAt: '2024-01-01T00:00:00.123456Z',
            ),
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'totp-1',
              totpInfo: auth1.GoogleCloudIdentitytoolkitV1TotpInfo(),
              enrolledAt: '1970-01-01T00:00:02Z',
            ),
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'phone-2',
              phoneInfo: '+16666666666',
              enrolledAt: '1970-01-01T00:00:03Z',
            ),
          ],
        ),
      );

      expect(settings.enrolledFactors, hasLength(3));
      expect(settings.enrolledFactors[0], isA<PhoneMultiFactorInfo>());
      expect(settings.enrolledFactors[1], isA<TotpMultiFactorInfo>());
      expect(settings.enrolledFactors[2], isA<PhoneMultiFactorInfo>());
    });

    test('toJson with TOTP factors', () {
      final settings = MultiFactorSettings.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          mfaInfo: [
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'totp-test',
              totpInfo: auth1.GoogleCloudIdentitytoolkitV1TotpInfo(),
              displayName: 'My App',
              enrolledAt: '1970-01-01T00:00:09.999Z',
            ),
          ],
        ),
      );

      final json = settings.toJson();
      final enrolledFactors = json['enrolledFactors']! as List;
      final totpFactor = enrolledFactors[0] as Map<String, dynamic>;
      expect(totpFactor['uid'], 'totp-test');
      expect(totpFactor['factorId'], 'totp');
      expect(totpFactor['displayName'], 'My App');
      expect(totpFactor['totpInfo'], isA<Map<String, dynamic>>());
    });
  });

  group('UserRecord', () {
    test('fromResponse throws when localId is missing', () {
      expect(
        () => UserRecord.fromResponse(
          auth1.GoogleCloudIdentitytoolkitV1UserInfo(),
        ),
        throwsA(
          isA<FirebaseAuthAdminException>().having(
            (e) => e.errorCode,
            'errorCode',
            AuthClientErrorCode.internalError,
          ),
        ),
      );
    });

    test('fromResponse with minimal fields', () {
      final user = UserRecord.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          localId: 'user-123',
          createdAt: '0',
        ),
      );

      expect(user.uid, 'user-123');
      expect(user.email, isNull);
      expect(user.emailVerified, false);
      expect(user.displayName, isNull);
      expect(user.photoUrl, isNull);
      expect(user.phoneNumber, isNull);
      expect(user.disabled, false);
      expect(user.passwordHash, isNull);
      expect(user.passwordSalt, isNull);
      expect(user.customClaims, isNull);
      expect(user.tenantId, isNull);
      expect(user.tokensValidAfterTime, isNull);
      expect(user.multiFactor, isNull);
    });

    test('fromResponse with disabled flag', () {
      final user = UserRecord.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          localId: 'user-disabled',
          createdAt: '0',
          disabled: true,
        ),
      );

      expect(user.disabled, true);
    });

    test('fromResponse redacts password hash when REDACTED', () {
      final user = UserRecord.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          localId: 'user-redacted',
          createdAt: '0',
          passwordHash: 'UkVEQUNURUQ=', // base64 encoded "REDACTED"
        ),
      );

      expect(user.passwordHash, isNull);
    });

    test('fromResponse preserves actual password hash', () {
      final user = UserRecord.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          localId: 'user-hash',
          createdAt: '0',
          passwordHash: 'actualHash123==',
        ),
      );

      expect(user.passwordHash, 'actualHash123==');
    });

    test('fromResponse parses customClaims JSON', () {
      final user = UserRecord.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          localId: 'user-claims',
          createdAt: '0',
          customAttributes: '{"role":"admin","level":5}',
        ),
      );

      expect(user.customClaims, isNotNull);
      expect(user.customClaims!['role'], 'admin');
      expect(user.customClaims!['level'], 5);
    });

    test('fromResponse parses tokensValidAfterTime', () {
      final user = UserRecord.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          localId: 'user-tokens',
          createdAt: '0',
          validSince: '1234567890',
        ),
      );

      expect(
        user.tokensValidAfterTime,
        DateTime.fromMillisecondsSinceEpoch(1234567890000, isUtc: true),
      );
    });

    test('fromResponse parses multiFactor when present', () {
      final user = UserRecord.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          localId: 'user-mfa',
          createdAt: '0',
          mfaInfo: [
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'mfa-123',
              phoneInfo: '+15555555555',
              enrolledAt: '2024-01-01T00:00:00.123456Z',
            ),
          ],
        ),
      );

      expect(user.multiFactor, isNotNull);
      expect(user.multiFactor!.enrolledFactors, hasLength(1));
    });

    test('fromResponse sets multiFactor to null when no enrolled factors', () {
      final user = UserRecord.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          localId: 'user-no-mfa',
          createdAt: '0',
          mfaInfo: [],
        ),
      );

      expect(user.multiFactor, isNull);
    });

    test('toJson serialization with minimal fields', () {
      final user = UserRecord.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          localId: 'user-json',
          createdAt: '0',
        ),
      );

      final json = user.toJson();
      expect(json['uid'], 'user-json');
      expect(json['disabled'], false);
      expect(json['emailVerified'], false);
      expect(json['metadata'], isNotNull);
      expect(json['providerData'], isList);
      expect(json['providerData'], isEmpty);
    });

    test('toJson serialization with all fields', () {
      final user = UserRecord.fromResponse(
        auth1.GoogleCloudIdentitytoolkitV1UserInfo(
          localId: 'user-full',
          createdAt: '1000',
          email: 'full@example.com',
          emailVerified: true,
          displayName: 'Full User',
          photoUrl: 'https://example.com/photo.jpg',
          phoneNumber: '+15555555555',
          disabled: true,
          passwordHash: 'hash123',
          salt: 'salt456',
          customAttributes: '{"admin":true}',
          tenantId: 'tenant-1',
          validSince: '2000',
          mfaInfo: [
            auth1.GoogleCloudIdentitytoolkitV1MfaEnrollment(
              mfaEnrollmentId: 'mfa-1',
              phoneInfo: '+11111111111',
              enrolledAt: '1970-01-01T00:00:03Z',
            ),
          ],
        ),
      );

      final json = user.toJson();
      expect(json['uid'], 'user-full');
      expect(json['email'], 'full@example.com');
      expect(json['emailVerified'], true);
      expect(json['displayName'], 'Full User');
      expect(json['photoURL'], 'https://example.com/photo.jpg');
      expect(json['phoneNumber'], '+15555555555');
      expect(json['disabled'], true);
      expect(json['passwordHash'], 'hash123');
      expect(json['passwordSalt'], 'salt456');
      expect(json['customClaims'], isNotNull);
      expect(json['tenantId'], 'tenant-1');
      expect(json['tokensValidAfterTime'], 'Thu, 01 Jan 1970 00:33:20 GMT');
      expect(json['multiFactor'], isNotNull);
    });
  });
}
