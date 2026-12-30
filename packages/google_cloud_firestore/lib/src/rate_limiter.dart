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

part of 'firestore.dart';

/// A helper for rate limiting operations using a token bucket algorithm.
///
/// Implements the Firebase 500/50/5 rule:
/// - Start at 500 operations per second
/// - Increase by 1.5x every 5 minutes
/// - Cap at a maximum (default 10,000 ops/sec)
///
/// Before each operation, the BulkWriter waits until it has enough capacity
/// to send the operation without exceeding the rate limit.
///
/// Mirrors `RateLimiter` in Node's `@google-cloud/firestore`. Every method
/// takes an optional request time so tests can drive the clock.
@internal
class RateLimiter {
  RateLimiter(
    this._initialCapacity,
    this._multiplier,
    this._multiplierMillis,
    this._maximumCapacity, {
    int? startTimeMillis,
  }) : _startTimeMillis = startTimeMillis ?? _now(),
       _availableTokens = _initialCapacity.toDouble() {
    _lastRefillTimeMillis = _startTimeMillis;
  }

  final int _initialCapacity;
  final double _multiplier;
  final int _multiplierMillis;
  final int _maximumCapacity;

  /// When this limiter was created. The capacity grows with the time elapsed
  /// since then.
  final int _startTimeMillis;

  /// Number of tokens available. Each operation consumes one token.
  double _availableTokens;

  /// When the token bucket was last refilled.
  late int _lastRefillTimeMillis;

  static int _now() => DateTime.now().millisecondsSinceEpoch;

  /// Tries to make the number of operations. Returns true if the request
  /// succeeded and false otherwise.
  bool tryMakeRequest(int numOperations, {int? requestTimeMillis}) {
    _refillTokens(requestTimeMillis ?? _now());
    if (numOperations <= _availableTokens) {
      _availableTokens -= numOperations;
      return true;
    }
    return false;
  }

  /// Returns the number of ms needed to make a request with the provided
  /// number of operations, 0 if it can be made now, or -1 if it is larger
  /// than the current capacity and can never be made.
  int getNextRequestDelayMs(int numOperations, {int? requestTimeMillis}) {
    final now = requestTimeMillis ?? _now();
    _refillTokens(now);
    if (numOperations <= _availableTokens) {
      return 0;
    }

    final capacity = calculateCapacity(now);
    if (capacity < numOperations) {
      return -1;
    }

    final requiredTokens = numOperations - _availableTokens;
    return (requiredTokens * 1000 / capacity).ceil();
  }

  /// Refills the number of available tokens based on how much time has elapsed
  /// since the last refill.
  ///
  /// Node throws when the request time is before the last refill. A wall clock
  /// that moves backwards would then fail a batch, so this adds no tokens and
  /// restarts the refill from the new time instead. Leaving the last refill
  /// time in the future would stop refills until the clock caught up.
  void _refillTokens(int requestTimeMillis) {
    if (requestTimeMillis < _lastRefillTimeMillis) {
      _lastRefillTimeMillis = requestTimeMillis;
      return;
    }

    final elapsedTime = requestTimeMillis - _lastRefillTimeMillis;
    final capacity = calculateCapacity(requestTimeMillis);
    final tokensToAdd = (elapsedTime * capacity / 1000).floorToDouble();
    if (tokensToAdd > 0) {
      _availableTokens = math.min(capacity, _availableTokens + tokensToAdd);
      _lastRefillTimeMillis = requestTimeMillis;
    }
  }

  /// The number of operations per second allowed at [requestTimeMillis].
  ///
  /// Starts at the initial capacity and is multiplied by the multiplier once
  /// per elapsed multiplier period, capped at the maximum capacity.
  @visibleForTesting
  double calculateCapacity(int requestTimeMillis) {
    final millisElapsed = math.max(0, requestTimeMillis - _startTimeMillis);
    final periods = millisElapsed ~/ _multiplierMillis;
    final scaled = math.pow(_multiplier, periods).toDouble() * _initialCapacity;
    return math.min(scaled, _maximumCapacity.toDouble()).floorToDouble();
  }

  /// For testing: Get available tokens.
  @visibleForTesting
  double get availableTokens => _availableTokens;

  /// For testing: Get maximum capacity.
  @visibleForTesting
  int get maximumCapacity => _maximumCapacity;
}
