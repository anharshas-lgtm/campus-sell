import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/board_post_model.dart';
import 'groq_service.dart';

class ReminderService {
  static const _channel = MethodChannel('com.company.campusmart/reminder');

  /// Opens the device's Calendar / Reminder app pre-filled for [date].
  static Future<void> openPhoneReminder(
    BuildContext context, {
    required BoardPostModel post,
    required DateTime date,
    String? explicitTime,
    String prefix = '',
  }) async {
    try {
      var start = date;
      bool hasTime = date.hour != 0 || date.minute != 0;

      if (!hasTime && explicitTime != null && explicitTime.isNotEmpty) {
        final parsed = GroqResult.parseTimeString(explicitTime);
        if (parsed != null) {
          start = DateTime(date.year, date.month, date.day, parsed.$1, parsed.$2);
          hasTime = true;
        }
      }

      // If no specific time was given, default reminder slot to 9:00 AM
      if (!hasTime) {
        start = DateTime(date.year, date.month, date.day, 9, 0);
      }
      final end = start.add(const Duration(hours: 1));

      final descParts = <String>[
        if (post.summary.isNotEmpty) post.summary,
        if (post.details.isNotEmpty) post.details,
      ];

      await _channel.invokeMethod('openCalendarReminder', {
        'title': prefix.isNotEmpty ? '$prefix${post.title}' : post.title,
        'description': descParts.join('\n\n'),
        'location': post.venue ?? '',
        'beginTime': start.millisecondsSinceEpoch,
        'endTime': end.millisecondsSinceEpoch,
        'allDay': false,
      });
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not open reminder app: $e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }
}
