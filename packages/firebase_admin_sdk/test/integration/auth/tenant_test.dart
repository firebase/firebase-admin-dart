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

// Firebase Tenant Integration Tests - Emulator Safe
//
// These tests work with Firebase Auth Emulator and test basic Tenant operations.
// For production-only tests (TOTP/MFA, tenant auth operations), see tenant_integration_prod_test.dart
//
// Run with:
//   FIREBASE_AUTH_EMULATOR_HOST=localhost:9099 dart test test/auth/tenant_integration_test.dart

@Tags(['firebase-emulator'])
library;

import 'package:firebase_admin_sdk/auth.dart';
import 'package:firebase_admin_sdk/src/app.dart';
import 'package:test/test.dart';

import '../../fixtures/auth/helpers.dart';

void main() {
  late Auth auth;
  late TenantManager tenantManager;

  setUp(() {
    auth = createAuthForTest();
    tenantManager = auth.tenantManager;
  });

  group('TenantManager', () {
    group('createTenant', () {
      test('creates tenant with minimal configuration', () async {
        final tenant = await tenantManager.createTenant(
          CreateTenantRequest(displayName: 'Test Tenant'),
        );

        expect(tenant.tenantId, isNotEmpty);
        expect(tenant.displayName, equals('Test Tenant'));
        expect(tenant.anonymousSignInEnabled, isFalse);
      });

      test('creates tenant with full configuration', () async {
        final tenant = await tenantManager.createTenant(
          CreateTenantRequest(
            displayName: 'Full Config Tenant',
            emailSignInConfig: EmailSignInProviderConfig(
              enabled: true,
              passwordRequired: false,
            ),
            anonymousSignInEnabled: true,
            multiFactorConfig: MultiFactorConfig(
              state: MultiFactorConfigState.enabled,
              factorIds: ['phone'],
            ),
            testPhoneNumbers: {'+11234567890': '123456'},
            smsRegionConfig: const AllowByDefaultSmsRegionConfig(
              disallowedRegions: ['US', 'CA'],
            ),
            recaptchaConfig: RecaptchaConfig(
              emailPasswordEnforcementState:
                  RecaptchaProviderEnforcementState.enforce,
              phoneEnforcementState: RecaptchaProviderEnforcementState.audit,
            ),
            passwordPolicyConfig: PasswordPolicyConfig(
              enforcementState: PasswordPolicyEnforcementState.enforce,
              forceUpgradeOnSignin: true,
              constraints: CustomStrengthOptionsConfig(
                requireUppercase: true,
                requireLowercase: true,
                requireNumeric: true,
                minLength: 8,
              ),
            ),
            emailPrivacyConfig: EmailPrivacyConfig(
              enableImprovedEmailPrivacy: true,
            ),
          ),
        );

        expect(tenant.tenantId, isNotEmpty);
        expect(tenant.displayName, equals('Full Config Tenant'));
        expect(tenant.anonymousSignInEnabled, isTrue);
        expect(tenant.emailSignInConfig, isNotNull);
        expect(tenant.emailSignInConfig!.enabled, isTrue);
        expect(tenant.emailSignInConfig!.passwordRequired, isFalse);
        expect(tenant.multiFactorConfig, isNotNull);
        expect(
          tenant.multiFactorConfig!.state,
          equals(MultiFactorConfigState.enabled),
        );

        // Note: The Firebase Auth Emulator may not support all advanced configuration
        // fields. These assertions are optional and will pass if the emulator
        // doesn't return these fields.
        if (tenant.testPhoneNumbers != null) {
          expect(tenant.testPhoneNumbers!['+11234567890'], equals('123456'));
        }
        if (tenant.smsRegionConfig != null) {
          expect(tenant.smsRegionConfig, isA<AllowByDefaultSmsRegionConfig>());
        }
      });

      test('throws on invalid display name', () async {
        expect(
          () =>
              tenantManager.createTenant(CreateTenantRequest(displayName: '')),
          throwsA(isA<FirebaseAuthAdminException>()),
        );
      });

      test('throws on invalid test phone number', () async {
        expect(
          () => tenantManager.createTenant(
            CreateTenantRequest(
              displayName: 'Test',
              testPhoneNumbers: {'invalid': '123456'},
            ),
          ),
          throwsA(isA<FirebaseAuthAdminException>()),
        );
      });

      test('throws on too many test phone numbers', () async {
        final testPhoneNumbers = <String, String>{};
        for (var i = 1; i <= 11; i++) {
          testPhoneNumbers['+1234567${i.toString().padLeft(4, '0')}'] =
              '123456';
        }

        expect(
          () => tenantManager.createTenant(
            CreateTenantRequest(
              displayName: 'Test',
              testPhoneNumbers: testPhoneNumbers,
            ),
          ),
          throwsA(isA<FirebaseAuthAdminException>()),
        );
      });
    });

    group('getTenant', () {
      test('retrieves existing tenant', () async {
        final createdTenant = await tenantManager.createTenant(
          CreateTenantRequest(displayName: 'Retrieve Test'),
        );

        final retrievedTenant = await tenantManager.getTenant(
          createdTenant.tenantId,
        );

        expect(retrievedTenant.tenantId, equals(createdTenant.tenantId));
        expect(retrievedTenant.displayName, equals('Retrieve Test'));
      });

      test('throws on non-existent tenant', () async {
        // Note: Firebase Auth Emulator has inconsistent behavior with non-existent
        // resources and may not throw proper errors. Skip this test for emulator.
        if (!Environment.isAuthEmulatorEnabled()) {
          expect(
            () => tenantManager.getTenant('non-existent-tenant-id'),
            throwsA(isA<FirebaseAuthAdminException>()),
          );
        }
      });

      test('throws on empty tenant ID', () async {
        expect(
          () => tenantManager.getTenant(''),
          throwsA(isA<FirebaseAuthAdminException>()),
        );
      });
    });

    group('updateTenant', () {
      test('updates tenant display name', () async {
        final tenant = await tenantManager.createTenant(
          CreateTenantRequest(displayName: 'Original Name'),
        );

        final updatedTenant = await tenantManager.updateTenant(
          tenant.tenantId,
          UpdateTenantRequest(displayName: 'Updated Name'),
        );

        expect(updatedTenant.tenantId, equals(tenant.tenantId));
        expect(updatedTenant.displayName, equals('Updated Name'));
      });

      test('updates tenant configuration', () async {
        final tenant = await tenantManager.createTenant(
          CreateTenantRequest(
            displayName: 'Config Update Test',
            anonymousSignInEnabled: false,
          ),
        );

        final updatedTenant = await tenantManager.updateTenant(
          tenant.tenantId,
          UpdateTenantRequest(
            anonymousSignInEnabled: true,
            emailSignInConfig: EmailSignInProviderConfig(
              enabled: true,
              passwordRequired: true,
            ),
          ),
        );

        expect(updatedTenant.anonymousSignInEnabled, isTrue);
        expect(updatedTenant.emailSignInConfig!.enabled, isTrue);
        expect(updatedTenant.emailSignInConfig!.passwordRequired, isTrue);
      });

      test('throws on invalid tenant ID', () async {
        // Note: Firebase Auth Emulator may not properly validate tenant IDs.
        // Skip this test for emulator.
        if (!Environment.isAuthEmulatorEnabled()) {
          expect(
            () => tenantManager.updateTenant(
              'invalid-tenant-id',
              UpdateTenantRequest(displayName: 'New Name'),
            ),
            throwsA(isA<FirebaseAuthAdminException>()),
          );
        }
      });
    });

    group('listTenants', () {
      test('lists all tenants', () async {
        // Create multiple tenants
        await tenantManager.createTenant(
          CreateTenantRequest(displayName: 'Tenant 1'),
        );
        await tenantManager.createTenant(
          CreateTenantRequest(displayName: 'Tenant 2'),
        );
        await tenantManager.createTenant(
          CreateTenantRequest(displayName: 'Tenant 3'),
        );

        final result = await tenantManager.listTenants();

        expect(result.tenants.length, greaterThanOrEqualTo(3));
        expect(result.tenants, isA<List<Tenant>>());
      });

      test('supports pagination', () async {
        // Create multiple tenants
        for (var i = 0; i < 5; i++) {
          await tenantManager.createTenant(
            CreateTenantRequest(displayName: 'Pagination Test $i'),
          );
        }

        final firstPage = await tenantManager.listTenants(maxResults: 2);

        expect(firstPage.tenants.length, equals(2));

        if (firstPage.pageToken != null) {
          final secondPage = await tenantManager.listTenants(
            maxResults: 2,
            pageToken: firstPage.pageToken,
          );

          expect(secondPage.tenants.length, greaterThan(0));
          expect(
            secondPage.tenants.first.tenantId,
            isNot(equals(firstPage.tenants.first.tenantId)),
          );
        }
      });
    });

    group('deleteTenant', () {
      test('deletes existing tenant', () async {
        final tenant = await tenantManager.createTenant(
          CreateTenantRequest(displayName: 'Delete Test'),
        );

        await tenantManager.deleteTenant(tenant.tenantId);

        // Note: Firebase Auth Emulator may not properly delete tenants or
        // may have eventual consistency. Skip verification for emulator.
        if (!Environment.isAuthEmulatorEnabled()) {
          expect(
            () => tenantManager.getTenant(tenant.tenantId),
            throwsA(isA<FirebaseAuthAdminException>()),
          );
        }
      });

      test('throws on deleting non-existent tenant', () async {
        // Note: Firebase Auth Emulator may silently succeed instead of throwing
        // on non-existent resources. Skip this test for emulator.
        if (!Environment.isAuthEmulatorEnabled()) {
          expect(
            () => tenantManager.deleteTenant('non-existent-tenant-id'),
            throwsA(isA<FirebaseAuthAdminException>()),
          );
        }
      });
    });

    group('authForTenant', () {
      test('returns TenantAwareAuth instance', () async {
        final tenant = await tenantManager.createTenant(
          CreateTenantRequest(displayName: 'Auth Test'),
        );

        final tenantAuth = tenantManager.authForTenant(tenant.tenantId);

        expect(tenantAuth, isA<TenantAwareAuth>());
        expect(tenantAuth.tenantId, equals(tenant.tenantId));
      });

      test('throws on empty tenant ID', () {
        expect(
          () => tenantManager.authForTenant(''),
          throwsA(isA<FirebaseAuthAdminException>()),
        );
      });
    });

    group('TenantAwareAuth - Tenant Isolation', () {
      Future<void> bestEffort(Future<Object?> Function() action) async {
        try {
          await action();
        } catch (_) {
          // Ignore teardown errors so cleanup completes and never masks failures.
        }
      }

      test(
        'isolates createUser, getUser, and listUsers between root and tenants',
        () async {
          final tenant1 = await tenantManager.createTenant(
            CreateTenantRequest(displayName: 'Isolation Tenant 1'),
          );
          addTearDown(
            () =>
                bestEffort(() => tenantManager.deleteTenant(tenant1.tenantId)),
          );
          final tenant2 = await tenantManager.createTenant(
            CreateTenantRequest(displayName: 'Isolation Tenant 2'),
          );
          addTearDown(
            () =>
                bestEffort(() => tenantManager.deleteTenant(tenant2.tenantId)),
          );

          final tenantAuth1 = tenantManager.authForTenant(tenant1.tenantId);
          final tenantAuth2 = tenantManager.authForTenant(tenant2.tenantId);
          final email =
              'isolated-${DateTime.now().microsecondsSinceEpoch}@example.com';

          final t1User = await tenantAuth1.createUser(
            CreateRequest(email: email),
          );
          addTearDown(
            () => bestEffort(() => tenantAuth1.deleteUser(t1User.uid)),
          );

          expect(t1User.tenantId, equals(tenant1.tenantId));
          expect(t1User.email, equals(email));

          // Visible within tenant1.
          final fetchedByUid = await tenantAuth1.getUser(t1User.uid);
          expect(fetchedByUid.uid, equals(t1User.uid));
          expect(fetchedByUid.tenantId, equals(tenant1.tenantId));

          final fetchedByEmail = await tenantAuth1.getUserByEmail(email);
          expect(fetchedByEmail.uid, equals(t1User.uid));

          final t1List = await tenantAuth1.listUsers();
          expect(t1List.users.map((u) => u.uid), contains(t1User.uid));

          // Not visible in root project or tenant2.
          await expectLater(
            () => auth.getUser(t1User.uid),
            throwsA(
              isA<FirebaseAuthAdminException>().having(
                (e) => e.code,
                'code',
                'auth/user-not-found',
              ),
            ),
          );
          await expectLater(
            () => tenantAuth2.getUser(t1User.uid),
            throwsA(
              isA<FirebaseAuthAdminException>().having(
                (e) => e.code,
                'code',
                'auth/user-not-found',
              ),
            ),
          );

          final rootList = await auth.listUsers();
          expect(rootList.users.map((u) => u.uid), isNot(contains(t1User.uid)));

          final t2List = await tenantAuth2.listUsers();
          expect(t2List.users.map((u) => u.uid), isNot(contains(t1User.uid)));

          // Same email can independently exist in root and tenant2.
          final rootUser = await auth.createUser(CreateRequest(email: email));
          addTearDown(() => bestEffort(() => auth.deleteUser(rootUser.uid)));
          final t2User = await tenantAuth2.createUser(
            CreateRequest(email: email),
          );
          addTearDown(
            () => bestEffort(() => tenantAuth2.deleteUser(t2User.uid)),
          );

          expect(rootUser.tenantId, isNull);
          expect(t2User.tenantId, equals(tenant2.tenantId));
        },
      );

      test(
        'isolates updateUser, setCustomUserClaims, deleteUser, and deleteUsers to the tenant',
        () async {
          final tenant = await tenantManager.createTenant(
            CreateTenantRequest(displayName: 'Mutation Isolation Tenant'),
          );
          addTearDown(
            () => bestEffort(() => tenantManager.deleteTenant(tenant.tenantId)),
          );
          final tenantAuth = tenantManager.authForTenant(tenant.tenantId);
          final ts = DateTime.now().microsecondsSinceEpoch;
          final sharedUid = 'shared-uid-$ts';

          final rootUser = await auth.createUser(
            CreateRequest(
              uid: sharedUid,
              email: 'root-$ts@example.com',
              displayName: 'Root User',
            ),
          );
          addTearDown(() => bestEffort(() => auth.deleteUser(rootUser.uid)));
          final tenantUser = await tenantAuth.createUser(
            CreateRequest(
              uid: sharedUid,
              email: 'tenant-$ts@example.com',
              displayName: 'Tenant User',
            ),
          );
          addTearDown(() => bestEffort(() => tenantAuth.deleteUser(sharedUid)));

          expect(rootUser.uid, equals(sharedUid));
          expect(tenantUser.uid, equals(sharedUid));
          expect(tenantUser.tenantId, equals(tenant.tenantId));

          // Updating tenant user leaves root user untouched.
          final updatedTenantUser = await tenantAuth.updateUser(
            sharedUid,
            UpdateRequest(displayName: 'Tenant User Updated'),
          );
          expect(updatedTenantUser.displayName, equals('Tenant User Updated'));
          expect(updatedTenantUser.tenantId, equals(tenant.tenantId));

          await tenantAuth.setCustomUserClaims(
            sharedUid,
            customUserClaims: {'tenantRole': 'member'},
          );

          final rootAfterUpdate = await auth.getUser(sharedUid);
          expect(rootAfterUpdate.displayName, equals('Root User'));
          expect(rootAfterUpdate.customClaims, isNull);

          final tenantAfterClaims = await tenantAuth.getUser(sharedUid);
          expect(
            tenantAfterClaims.customClaims,
            containsPair('tenantRole', 'member'),
          );

          // Deleting tenant user leaves root user intact.
          await tenantAuth.deleteUser(sharedUid);

          await expectLater(
            () => tenantAuth.getUser(sharedUid),
            throwsA(
              isA<FirebaseAuthAdminException>().having(
                (e) => e.code,
                'code',
                'auth/user-not-found',
              ),
            ),
          );
          final rootAfterDelete = await auth.getUser(sharedUid);
          expect(rootAfterDelete.uid, equals(sharedUid));

          // Batch deleting in tenant leaves root user intact.
          final batchUser = await tenantAuth.createUser(
            CreateRequest(
              uid: sharedUid,
              email: 'tenant-batch-$ts@example.com',
            ),
          );
          final deleteResult = await tenantAuth.deleteUsers([batchUser.uid]);
          expect(deleteResult.successCount, equals(1));
          expect(deleteResult.failureCount, equals(0));

          await expectLater(
            () => tenantAuth.getUser(batchUser.uid),
            throwsA(
              isA<FirebaseAuthAdminException>().having(
                (e) => e.code,
                'code',
                'auth/user-not-found',
              ),
            ),
          );
          final rootAfterBatchDelete = await auth.getUser(sharedUid);
          expect(rootAfterBatchDelete.uid, equals(sharedUid));
        },
      );

      test(
        'isolates importUsers and rejects records with invalid or mismatching tenantId',
        () async {
          final tenant1 = await tenantManager.createTenant(
            CreateTenantRequest(displayName: 'Import Tenant 1'),
          );
          addTearDown(
            () =>
                bestEffort(() => tenantManager.deleteTenant(tenant1.tenantId)),
          );
          final tenant2 = await tenantManager.createTenant(
            CreateTenantRequest(displayName: 'Import Tenant 2'),
          );
          addTearDown(
            () =>
                bestEffort(() => tenantManager.deleteTenant(tenant2.tenantId)),
          );
          final tenantAuth1 = tenantManager.authForTenant(tenant1.tenantId);
          final tenantAuth2 = tenantManager.authForTenant(tenant2.tenantId);
          final ts = DateTime.now().microsecondsSinceEpoch;
          final importedUid = 'imported-$ts';

          final importResult = await tenantAuth1.importUsers([
            UserImportRecord(
              uid: importedUid,
              email: 'imported-$ts@example.com',
            ),
          ]);
          if (importResult.successCount > 0) {
            addTearDown(
              () => bestEffort(() => tenantAuth1.deleteUser(importedUid)),
            );
          }

          expect(importResult.successCount, equals(1));
          expect(importResult.failureCount, equals(0));

          final importedUser = await tenantAuth1.getUser(importedUid);
          expect(importedUser.tenantId, equals(tenant1.tenantId));

          await expectLater(
            () => auth.getUser(importedUid),
            throwsA(
              isA<FirebaseAuthAdminException>().having(
                (e) => e.code,
                'code',
                'auth/user-not-found',
              ),
            ),
          );
          await expectLater(
            () => tenantAuth2.getUser(importedUid),
            throwsA(
              isA<FirebaseAuthAdminException>().having(
                (e) => e.code,
                'code',
                'auth/user-not-found',
              ),
            ),
          );

          final invalidTenantResult = await tenantAuth1.importUsers([
            UserImportRecord(
              uid: 'empty-tenant-$ts',
              email: 'empty-tenant-$ts@example.com',
              tenantId: '',
            ),
          ]);
          expect(invalidTenantResult.successCount, equals(0));
          expect(invalidTenantResult.failureCount, equals(1));
          expect(
            invalidTenantResult.errors.single.error.code,
            equals('auth/invalid-tenant-id'),
          );

          await expectLater(
            () => tenantAuth1.importUsers([
              UserImportRecord(
                uid: 'mismatch-$ts',
                email: 'mismatch-$ts@example.com',
                tenantId: tenant2.tenantId,
              ),
            ]),
            throwsA(
              isA<FirebaseAuthAdminException>().having(
                (e) => e.code,
                'code',
                'auth/mismatching-tenant-id',
              ),
            ),
          );
        },
      );

      test('generates tenant-scoped password reset link', () async {
        final tenant = await tenantManager.createTenant(
          CreateTenantRequest(displayName: 'OOB Link Tenant'),
        );
        addTearDown(
          () => bestEffort(() => tenantManager.deleteTenant(tenant.tenantId)),
        );
        final tenantAuth = tenantManager.authForTenant(tenant.tenantId);
        final email =
            'oob-${DateTime.now().microsecondsSinceEpoch}@example.com';

        final user = await tenantAuth.createUser(CreateRequest(email: email));
        addTearDown(() => bestEffort(() => tenantAuth.deleteUser(user.uid)));

        final link = await tenantAuth.generatePasswordResetLink(email);
        expect(link, isNotEmpty);
        expect(
          Uri.parse(link).queryParameters['tenantId'],
          equals(tenant.tenantId),
        );

        // Root auth cannot generate an OOB link for a tenant-only user.
        // Uses generateEmailVerificationLink rather than generatePasswordResetLink
        // so the check is independent of the shared root project's
        // enableImprovedEmailPrivacy setting.
        await expectLater(
          () => auth.generateEmailVerificationLink(email),
          throwsA(
            isA<FirebaseAuthAdminException>().having(
              (e) => e.code,
              'code',
              'auth/user-not-found',
            ),
          ),
        );
      });
    });
  });
}
