import Testing

/// Holds every test of this target that runs on the main actor, so they run
/// one at a time: `extension MainActorTests { @MainActor struct … }`.
///
/// Only one runs on the main actor at a time anyway. Started in parallel,
/// each one's time limit also counts its wait for the main actor, so a test
/// of a few milliseconds can fail on the length of the whole bundle.
///
/// No `.timeLimit` here: the shortest limit that applies wins, so one here
/// would cut a suite that sets a longer one. A struct, not an enum: a test
/// outside any suite sits here as its method.
///
/// `scripts/lint_main_actor_tests.py` fails on a test left outside.
@Suite(.serialized)
struct MainActorTests {}
