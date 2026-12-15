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

import 'package:google_cloud_firestore/src/firestore.dart';
import 'package:test/test.dart';

void main() {
  group('RateLimiter', () {
    group('accepts and rejects requests based on capacity', () {
      test('initial available tokens equal the initial capacity', () {
        final limiter = RateLimiter(500, 1.5, 5 * 60 * 1000, 1000 * 1000);
        expect(limiter.availableTokens, closeTo(500, 1));
      });

      test('tryMakeRequest succeeds when within available capacity', () {
        final limiter = RateLimiter(500, 1.5, 5 * 60 * 1000, 1000 * 1000);
        expect(limiter.tryMakeRequest(500), isTrue);
      });

      test('tryMakeRequest deducts tokens from available balance', () {
        final limiter = RateLimiter(500, 1.5, 5 * 60 * 1000, 1000 * 1000);
        limiter.tryMakeRequest(200);
        expect(limiter.availableTokens, closeTo(300, 1));
      });

      test(
        'tryMakeRequest returns false when request exceeds available tokens',
        () {
          final limiter = RateLimiter(500, 1.5, 5 * 60 * 1000, 1000 * 1000);
          limiter.tryMakeRequest(500);
          expect(limiter.tryMakeRequest(1), isFalse);
        },
      );
    });

    group('getNextRequestDelayMs()', () {
      test('returns 0 when request is exactly equal to available tokens', () {
        final limiter = RateLimiter(500, 1.5, 5 * 60 * 1000, 1000 * 1000);
        expect(limiter.getNextRequestDelayMs(500), 0);
      });

      test('returns 0 when request is less than available tokens', () {
        final limiter = RateLimiter(500, 1.5, 5 * 60 * 1000, 1000 * 1000);
        expect(limiter.getNextRequestDelayMs(100), 0);
      });

      test('returns -1 when request exceeds maximum capacity', () {
        final limiter = RateLimiter(500, 1.5, 5 * 60 * 1000, 500);
        expect(limiter.getNextRequestDelayMs(501), -1);
      });
    });

    // Ported from nodejs-firestore dev/test/rate-limiter.ts.
    group('with a controlled clock', () {
      late RateLimiter limiter;

      setUp(() {
        limiter = RateLimiter(
          500,
          1.5,
          5 * 60 * 1000,
          1000000,
          startTimeMillis: 0,
        );
      });

      test('accepts and rejects requests based on capacity', () {
        expect(limiter.tryMakeRequest(250, requestTimeMillis: 0), isTrue);
        expect(limiter.tryMakeRequest(250, requestTimeMillis: 0), isTrue);

        // Once tokens have been used, further requests should fail.
        expect(limiter.tryMakeRequest(1, requestTimeMillis: 0), isFalse);

        // Tokens will only refill up to max capacity.
        expect(limiter.tryMakeRequest(501, requestTimeMillis: 1000), isFalse);
        expect(limiter.tryMakeRequest(500, requestTimeMillis: 1000), isTrue);

        // Tokens will refill incrementally based on the number of ms elapsed.
        expect(limiter.tryMakeRequest(250, requestTimeMillis: 1499), isFalse);
        expect(limiter.tryMakeRequest(249, requestTimeMillis: 1500), isTrue);

        // Scales with multiplier.
        expect(
          limiter.tryMakeRequest(751, requestTimeMillis: (5 * 60 - 1) * 1000),
          isFalse,
        );
        expect(
          limiter.tryMakeRequest(751, requestTimeMillis: 5 * 60 * 1000),
          isFalse,
        );
        expect(
          limiter.tryMakeRequest(750, requestTimeMillis: 5 * 60 * 1000),
          isTrue,
        );

        // Tokens will never exceed capacity.
        expect(
          limiter.tryMakeRequest(751, requestTimeMillis: (5 * 60 + 3) * 1000),
          isFalse,
        );
      });

      // Node throws here instead.
      test('restarts refilling when the clock moves backwards', () {
        const t = (5 * 60 + 3) * 1000;
        expect(limiter.tryMakeRequest(750, requestTimeMillis: t), isTrue);
        expect(limiter.availableTokens, 0);

        // A request time before the last refill adds no tokens.
        expect(limiter.tryMakeRequest(1, requestTimeMillis: t - 1000), isFalse);
        expect(limiter.availableTokens, 0);

        // Refills resume from the earlier time instead of waiting for the
        // clock to pass the last refill again.
        expect(limiter.tryMakeRequest(75, requestTimeMillis: t - 900), isTrue);
      });

      test('calculates the number of ms needed to place the next request', () {
        // Should return 0 if there are enough tokens for the request.
        var timestamp = 0;
        expect(
          limiter.getNextRequestDelayMs(500, requestTimeMillis: timestamp),
          0,
        );

        // Should factor in remaining tokens when calculating the time.
        expect(
          limiter.tryMakeRequest(250, requestTimeMillis: timestamp),
          isTrue,
        );
        expect(
          limiter.getNextRequestDelayMs(500, requestTimeMillis: timestamp),
          500,
        );

        // Once tokens have been used, should calculate time before next
        // request.
        timestamp = 1000;
        expect(
          limiter.tryMakeRequest(500, requestTimeMillis: timestamp),
          isTrue,
        );
        expect(
          limiter.getNextRequestDelayMs(100, requestTimeMillis: timestamp),
          200,
        );
        expect(
          limiter.getNextRequestDelayMs(250, requestTimeMillis: timestamp),
          500,
        );
        expect(
          limiter.getNextRequestDelayMs(500, requestTimeMillis: timestamp),
          1000,
        );
        expect(
          limiter.getNextRequestDelayMs(501, requestTimeMillis: timestamp),
          -1,
        );

        // Scales with multiplier.
        timestamp = 5 * 60 * 1000;
        expect(
          limiter.tryMakeRequest(750, requestTimeMillis: timestamp),
          isTrue,
        );
        expect(
          limiter.getNextRequestDelayMs(250, requestTimeMillis: timestamp),
          334,
        );
        expect(
          limiter.getNextRequestDelayMs(500, requestTimeMillis: timestamp),
          667,
        );
        expect(
          limiter.getNextRequestDelayMs(750, requestTimeMillis: timestamp),
          1000,
        );
        expect(
          limiter.getNextRequestDelayMs(751, requestTimeMillis: timestamp),
          -1,
        );
      });

      test('returns 0 delay when the request uses every available token', () {
        // Fill the bucket to 750 after the first ramp-up, then step the clock
        // back below it, where capacity is 500.
        const t = 5 * 60 * 1000;
        expect(limiter.tryMakeRequest(0, requestTimeMillis: t + 2000), isTrue);
        expect(
          limiter.getNextRequestDelayMs(750, requestTimeMillis: t - 1000),
          0,
        );
        expect(
          limiter.tryMakeRequest(750, requestTimeMillis: t - 1000),
          isTrue,
        );
      });

      // Regression test for https://github.com/firebase/firebase-admin-dart/issues/376.
      test('refills after the initial tokens are spent', () {
        expect(limiter.tryMakeRequest(500, requestTimeMillis: 0), isTrue);
        expect(limiter.getNextRequestDelayMs(20, requestTimeMillis: 0), 40);
        expect(limiter.tryMakeRequest(50, requestTimeMillis: 100), isTrue);
      });

      test('calculates the maximum number of operations correctly', () {
        expect(limiter.calculateCapacity(0), 500);
        expect(limiter.calculateCapacity(5 * 60 * 1000), 750);
        expect(limiter.calculateCapacity(10 * 60 * 1000), 1125);
        expect(limiter.calculateCapacity(15 * 60 * 1000), 1687);
        expect(limiter.calculateCapacity(90 * 60 * 1000), 738945);

        // Check that maximum rate limit is enforced.
        expect(limiter.calculateCapacity(1000 * 60 * 1000), 1000000);
      });
    });

    group('calculateCapacity()', () {
      test('maximumCapacity getter returns configured maximum', () {
        final limiter = RateLimiter(500, 1.5, 5 * 60 * 1000, 10000);
        expect(limiter.maximumCapacity, 10000);
      });

      test('maximumCapacity uses 500/50/5 default BulkWriter limits', () {
        final limiter = RateLimiter(500, 1.5, 5 * 60 * 1000, 10000);
        expect(limiter.maximumCapacity, 10000);
        expect(limiter.availableTokens, closeTo(500, 1));
      });
    });
  });
}
