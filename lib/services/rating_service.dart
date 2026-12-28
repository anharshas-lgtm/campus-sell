import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:in_app_review/in_app_review.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'user_service.dart';

/// Handles automatic Play Store rating prompts and manual "Rate App" launches.
///
/// There is NO custom rating dialog any more — everything goes straight to
/// the native Google Play in-app review sheet (or the Play Store listing as
/// a fallback).
class RatingService {
  RatingService._();

  static final InAppReview _review = InAppReview.instance;
  static bool _checkedThisLaunch = false;

  /// Checks whether the user is eligible for an automatic rating prompt
  /// (after at least 3 app opens, no prompt in the last 30 days, and not
  /// already rated) and pops the Play Store rating sheet directly if so.
  ///
  /// Uses local [SharedPreferences] for `appOpenCount` and cached [UserService]
  /// data so normal app launches perform 0 Firestore reads or writes on `users`.
  static Future<void> maybePromptForRating(BuildContext context) async {
    if (_checkedThisLaunch) return;
    _checkedThisLaunch = true;

    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final countKey = 'local_app_open_count_${user.uid}';
      final openCount = (prefs.getInt(countKey) ?? 0) + 1;
      await prefs.setInt(countKey, openCount);

      final data = await UserService().getCurrentUserDataOnce(user.uid);
      if (data == null) return;

      // Users who rated through the old custom dialog are never prompted again.
      if (data['hasRatedApp'] == true) return;
      if (openCount < 3) return;

      final lastPrompt = data['lastRatingPromptedAt'];
      if (lastPrompt is Timestamp) {
        final daysSince =
            DateTime.now().difference(lastPrompt.toDate()).inDays;
        if (daysSince < 30) return;
      }

      if (!context.mounted) return;
      await FirebaseFirestore.instance.collection('users').doc(user.uid).update({
        'lastRatingPromptedAt': FieldValue.serverTimestamp(),
      });

      // Directly show the native Play Store rating sheet.
      await openPlayStoreReview();
    } catch (_) {
      // Never block user flow if rating telemetry fails.
    }
  }

  /// Launches the native Google Play In-App Review sheet if available; when
  /// [fromUserTap] is true and Play Core suppresses or fails to show the sheet,
  /// falls back to opening the Play Store listing directly so the tap never
  /// silently does nothing.
  static Future<void> openPlayStoreReview({bool fromUserTap = false}) async {
    if (!fromUserTap) {
      try {
        if (await _review.isAvailable()) {
          await _review.requestReview();
          return;
        }
      } catch (_) {}
      return;
    }

    bool reviewShown = false;
    final watcher = _ReviewLifecycleWatcher();
    WidgetsBinding.instance.addObserver(watcher);
    try {
      if (!kIsWeb && await _review.isAvailable()) {
        await _review.requestReview();
        // Give Android lifecycle callback a brief moment to settle.
        await Future.delayed(const Duration(milliseconds: 220));
        reviewShown = watcher.wentInactive;
      }
    } catch (_) {
      reviewShown = false;
    } finally {
      WidgetsBinding.instance.removeObserver(watcher);
    }

    if (!reviewShown) {
      await _openStorePage();
    }
  }

  static Future<void> _openStorePage() async {
    try {
      await _review.openStoreListing();
      return;
    } catch (_) {}

    String packageId = 'com.company.campusmart';
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.packageName.isNotEmpty) {
        packageId = info.packageName;
      }
    } catch (_) {}

    final marketUri = Uri.parse('market://details?id=$packageId');
    try {
      if (await canLaunchUrl(marketUri) &&
          await launchUrl(marketUri, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {}

    final webUri =
        Uri.parse('https://play.google.com/store/apps/details?id=$packageId');
    try {
      await launchUrl(webUri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }
}

class _ReviewLifecycleWatcher with WidgetsBindingObserver {
  bool wentInactive = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      wentInactive = true;
    }
  }
}