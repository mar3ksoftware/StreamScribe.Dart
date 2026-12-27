// Example annotated model for streamscribe_generator.
//
// Run `dart run build_runner build` in this package to regenerate
// player.scribe.g.dart from these annotations; the checked-in part
// file is the expected output, so the example also compiles before
// the first build. Then run with `dart example/player.dart`.
import 'dart:typed_data';

import 'package:streamscribe/streamscribe.dart';

part 'player.scribe.g.dart';

/// Player movement mode; encoded as its int32 ordinal.
enum Mode { slow, fast }

/// A player state message. Wire names default to the field names.
@ScribeModel()
class Player {
  /// Creates a player.
  const Player({
    required this.id,
    required this.name,
    required this.score,
    required this.inventory,
    required this.mode,
    this.homeTown,
    required this.lastSeen,
  });

  /// Player id (uint32 on the wire).
  @ScribeField(order: 0, type: 'uint32')
  final int id;

  /// Display name.
  @ScribeField(order: 1)
  final String name;

  /// Score, varint-encoded.
  @ScribeField(order: 2, format: 'varInt32')
  final int score;

  /// Item names.
  @ScribeField(order: 3)
  final List<String> inventory;

  /// Movement mode.
  @ScribeField(order: 4)
  final Mode mode;

  /// Home town; only present in fast mode.
  @ScribeField(order: 5, when: 'mode == fast')
  final String? homeTown;

  /// Last activity time (UTC).
  @ScribeField(order: 6)
  final DateTime lastSeen;
}

void _check(bool ok, String what) {
  if (!ok) throw StateError('FAILED: $what');
}

void main() {
  final fast = Player(
    id: 7,
    name: 'Ada',
    score: -42,
    inventory: ['sword', 'shield'],
    mode: Mode.fast,
    homeTown: 'Lagos',
    lastSeen: DateTime.utc(2026, 12, 26, 12, 30),
  );
  final Uint8List bytes = fast.toScribeBytes();
  final Player back = playerFromScribeBytes(bytes);
  _check(back.id == 7, 'id');
  _check(back.name == 'Ada', 'name');
  _check(back.score == -42, 'score');
  _check(back.inventory.join(',') == 'sword,shield', 'inventory');
  _check(back.mode == Mode.fast, 'mode');
  _check(back.homeTown == 'Lagos', 'homeTown');
  _check(back.lastSeen == fast.lastSeen, 'lastSeen');
  // Annotated and hand-built schemas must agree byte for byte.
  final handBuilt = serialize(playerModelDef(), playerToRow(fast));
  _check(bytes.length == handBuilt.length, 'length');
  for (var i = 0; i < bytes.length; i++) {
    _check(bytes[i] == handBuilt[i], 'byte $i');
  }

  final slow = Player(
    id: 8,
    name: 'Bo',
    score: 3,
    inventory: const [],
    mode: Mode.slow,
    lastSeen: DateTime.utc(2026, 1, 1),
  );
  final Player slowBack = playerFromScribeBytes(slow.toScribeBytes());
  _check(slowBack.mode == Mode.slow, 'slow mode');
  // When-gated absent members read back as the type default ('' for
  // string) — in every port; absence is not distinguishable from it.
  _check(slowBack.homeTown == '', 'slow homeTown default');

  // copyWith (generated): omitted fields keep current values.
  final renamed = fast.copyWith(name: 'Grace');
  _check(renamed.name == 'Grace' && renamed.id == fast.id, 'copyWith');

  print('streamscribe_generator example: ok (${bytes.length} bytes)');
}
