/// Marks the plan's sessions carry, shared by the phone and the desktop.
library;

/// The reason stored for a past session nothing was recorded for. It is not
/// something the athlete decided.
const noActivityReason = 'No matching activity';

/// `modifiedBy` of a session the athlete marked as not done: no activity
/// completes it by itself any more, only by hand.
const undoneByAthlete = 'athlete_undone';
