import 'package:flutter/material.dart';

import '../utils/widgets.dart';
import 'sync_engine.dart';

/// The message for a record that was saved and sent to the cloud.
/// [what] is how the record is named, for example "INV-0012".
String cloudSaveMessage(CloudSaveResult result, String what, {String verb = 'saved'}) {
  switch (result.outcome) {
    case CloudSaveOutcome.saved:
      return '$what $verb';
    case CloudSaveOutcome.slow:
      // Not confirmed by the server yet: never call it saved. The same upload is
      // checked again (the server ignores a repeat), so it must not be entered again.
      return '$what is not confirmed yet: the connection is slow. Don’t enter it again — '
          'Billket is checking whether it reached the server.';
    case CloudSaveOutcome.refused:
      if (result.isPlanLimit) {
        return "$what is over your plan's limit, so it is only on this phone. Upgrade to save it to the cloud.";
      }
      return '$what could not be saved to the cloud: ${result.message ?? 'the server refused it'}';
  }
}

/// Shows [cloudSaveMessage]; refusals are shown as errors.
void showCloudSaveMessage(BuildContext context, CloudSaveResult result, String what, {String verb = 'saved'}) {
  showAppMessage(
    context,
    cloudSaveMessage(result, what, verb: verb),
    error: result.outcome == CloudSaveOutcome.refused,
  );
}
