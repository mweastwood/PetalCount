import '../models/notification_preferences.dart';
import '../models/user_role.dart';

class NotificationMessage {
  final String title;
  final String body;

  const NotificationMessage({required this.title, required this.body});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NotificationMessage &&
          runtimeType == other.runtimeType &&
          title == other.title &&
          body == other.body;

  @override
  int get hashCode => title.hashCode ^ body.hashCode;

  @override
  String toString() => '$title: $body';
}

class CycleNotificationFormatter {
  static const String husbandFertilePatternBody =
      'Cycle Update: Fertile mucus pattern recorded today. A great time to show extra love, buy flowers, or plan a thoughtful gesture!';
  static const String wifeFertilePatternBody =
      "Fertile Pattern Logged: Today's observation indicates potential fertility (peak-type mucus / non-BIP pattern).";

  static const String husbandPeakDayBody =
      'Peak Day identified: The fertility window count (P+1 to P+3) is underway.';
  static const String wifePeakDayBody =
      'Peak Day recorded: Entering post-peak phase (P+1 through P+3 count).';

  static const String husbandKindnessSupportBody =
      'Reminder to be kind: Your spouse is transitioning cycle phases. Extra gentleness, words of affirmation, and support go a long way today!';
  static const String wifeKindnessSupportBody =
      'Reminder to be kind: You are transitioning cycle phases. Extra gentleness, words of affirmation, and support go a long way today!';

  static const String husbandDailyReminderBody =
      "Reminder to check in with your spouse on today's chart entry.";
  static const String wifeDailyReminderBody =
      'Reminder to log your Creighton observations for today.';

  static const String husbandBreastSelfExamBody =
      'Cycle Day 7 Health Reminder: Today is routine Breast Self-Exam day for your spouse.';
  static const String wifeBreastSelfExamBody =
      'Cycle Day 7: Today is your recommended day for a routine Breast Self-Exam (BSE).';

  static NotificationMessage fertilePatternMessage(UserRole role) {
    switch (role) {
      case UserRole.husband:
        return const NotificationMessage(
          title: '🌸 Cycle Update',
          body: husbandFertilePatternBody,
        );
      case UserRole.wife:
        return const NotificationMessage(
          title: '🌸 Fertile Pattern Logged',
          body: wifeFertilePatternBody,
        );
    }
  }

  static NotificationMessage peakDayMessage(
    UserRole role, {
    String? peakLabel,
  }) {
    if (peakLabel == '1' || peakLabel == '2' || peakLabel == '3') {
      switch (role) {
        case UserRole.husband:
          return NotificationMessage(
            title: '🌿 Post-Peak Day P+$peakLabel',
            body:
                'Post-Peak count P+$peakLabel is underway today in the fertility window.',
          );
        case UserRole.wife:
          return NotificationMessage(
            title: '🌿 Post-Peak Day P+$peakLabel',
            body: 'Post-Peak day P+$peakLabel recorded in your cycle count.',
          );
      }
    }
    switch (role) {
      case UserRole.husband:
        return const NotificationMessage(
          title: '🌿 Peak Day Update',
          body: husbandPeakDayBody,
        );
      case UserRole.wife:
        return const NotificationMessage(
          title: '🌿 Peak Day Recorded',
          body: wifePeakDayBody,
        );
    }
  }

  static NotificationMessage kindnessSupportMessage(UserRole role) {
    switch (role) {
      case UserRole.husband:
        return const NotificationMessage(
          title: '❤️ Reminder to be Kind',
          body: husbandKindnessSupportBody,
        );
      case UserRole.wife:
        return const NotificationMessage(
          title: '❤️ Phase Support',
          body: wifeKindnessSupportBody,
        );
    }
  }

  static NotificationMessage dailyLoggingReminder(UserRole role) {
    switch (role) {
      case UserRole.husband:
        return const NotificationMessage(
          title: '📝 Daily Chart Check-In',
          body: husbandDailyReminderBody,
        );
      case UserRole.wife:
        return const NotificationMessage(
          title: '📝 Daily Observation Reminder',
          body: wifeDailyReminderBody,
        );
    }
  }

  static NotificationMessage breastSelfExamMessage(UserRole role) {
    switch (role) {
      case UserRole.husband:
        return const NotificationMessage(
          title: '🩺 Health Check-In Reminder',
          body: husbandBreastSelfExamBody,
        );
      case UserRole.wife:
        return const NotificationMessage(
          title: '🩺 Routine Day 7 Reminder',
          body: wifeBreastSelfExamBody,
        );
    }
  }

  static NotificationMessage dailyReminderPushMessage() {
    return const NotificationMessage(
      title: 'Daily Observation Reminder',
      body: "Don't forget to log your Creighton observations for today!",
    );
  }

  static NotificationMessage encryptedChartUpdatePushMessage() {
    return const NotificationMessage(
      title: 'PetalCount',
      body: 'Your partner updated the chart',
    );
  }

  static NotificationMessage collaboratorFertilityPushMessage({
    required UserRole recipientRole,
    required NotificationPreferences preferences,
    String? peakDayLabel,
  }) {
    final fertilePatternAlertsEnabled = preferences.fertilePatternAlerts;
    final partnerSupportRemindersEnabled = preferences.partnerSupportReminders;
    final hasPeakLabel = peakDayLabel != null && peakDayLabel.trim().isNotEmpty;

    String notificationTitle = 'Fertile Pattern Detected';
    String notificationBody = recipientRole == UserRole.husband
        ? 'Partner alert: Your chart indicates a fertile mucus pattern today.'
        : 'Your latest observation indicates a fertile mucus pattern today.';

    if (hasPeakLabel && fertilePatternAlertsEnabled) {
      final normalizedPeakLabel = peakDayLabel.trim();
      notificationTitle = normalizedPeakLabel == 'P'
          ? 'Peak Day Identified'
          : 'Peak +$normalizedPeakLabel Count';
      notificationBody = recipientRole == UserRole.husband
          ? 'Partner alert: Today is marked as Peak ($normalizedPeakLabel) on your shared chart.'
          : 'Today is marked as Peak ($normalizedPeakLabel) on your chart.';
    } else if (!fertilePatternAlertsEnabled && partnerSupportRemindersEnabled) {
      notificationTitle = recipientRole == UserRole.husband
          ? 'Kindness & Support Reminder'
          : 'Self-Care Reminder';
      notificationBody = recipientRole == UserRole.husband
          ? 'Your chart is in a fertile phase—a thoughtful gesture or word of encouragement goes a long way today!'
          : 'You are in a fertile phase—remember to take a moment for rest and self-care today.';
    }

    return NotificationMessage(
      title: notificationTitle,
      body: notificationBody,
    );
  }
}
