const { onDocumentCreated, onDocumentWritten } = require("firebase-functions/v2/firestore");
const { logger } = require("firebase-functions");
const { initializeApp } = require("firebase-admin/app");
const { getFirestore } = require("firebase-admin/firestore");
const { getMessaging } = require("firebase-admin/messaging");

initializeApp();

// ==========================================
// 1. NOTIFY NEW CAMPUSSELL AD
// ==========================================

exports.notifyNewAd = onDocumentCreated("ads/{adId}", async (event) => {
  const ad = event.data.data();

  if (!ad || !ad.campusId) return;

  const topic = `campus_${ad.campusId.replace(/[^a-zA-Z0-9]/g, "_")}`;

  const adLabel = ad.title && String(ad.title).trim() ? ad.title : "an item";
  const body =
    ad.adType === "donate"
      ? `${ad.postedByName} posted "${adLabel}" for FREE`
      : ad.adType === "wanted"
      ? `${ad.postedByName} is looking for "${adLabel}" (Budget ₹${ad.price || 0})`
      : `${ad.postedByName} posted "${adLabel}" for ₹${ad.price}`;

  const message = {
    notification: {
      title: `New item on CampuSova 🛍️`,
      body,
    },
    data: {
      adId: event.params.adId,
      campusId: ad.campusId,
    },
    android: {
      priority: "high",
      notification: {
        channelId: "high_importance_channel",
      },
    },
    topic: topic,
  };

  await getMessaging().send(message);
});

// ==========================================
// 2. NOTIFY NEW CAMPUS BOARD POST
//    - Untargeted -> campus_<id>_board_v2 topic
//    - Targeted (programme / dept / year) -> matching v2+ user tokens
// ==========================================

function isVersionAtLeast2(version) {
  if (!version) return false;
  const clean = String(version).split("+")[0].split("-")[0].trim();
  const major = parseInt(clean.split(".")[0], 10);
  return !Number.isNaN(major) && major >= 2;
}

function matchesList(targets, actual) {
  if (!Array.isArray(targets) || targets.length === 0) return true;
  const val = String(actual || "").trim().toLowerCase();
  if (!val) return false;
  return targets.some((t) => String(t).trim().toLowerCase() === val);
}

exports.notifyNewBoardPost = onDocumentCreated(
  "board_posts/{postId}",
  async (event) => {
    logger.info("========== BOARD NOTIFICATION STARTED ==========");

    try {
      if (!event.data) {
        logger.error("BOARD DEBUG ERROR: Event data is missing");
        return;
      }

      const post = event.data.data();
      if (!post || !post.campusId || post.isActive === false) {
        logger.info("BOARD DEBUG: Skipping empty/inactive/missing-campus post");
        return;
      }

      const campusId = String(post.campusId);
      const rawCategory = String(post.category || "general").trim() || "general";
      const safeCategory = rawCategory.replace(/[^a-zA-Z0-9]/g, "_");
      const CATEGORY_LABELS = {
        general: "General",
        announcements: "Announcements",
        academics: "Academics",
        events: "Events",
        placements: "Placements",
        administration: "Administration",
        research: "Research",
        sports: "Sports",
        culturals: "Culturals",
        exams: "Exams",
        lost_found: "Lost & Found",
      };
      const catLabel = CATEGORY_LABELS[rawCategory] || rawCategory;
      const title = catLabel;
      const body = post.title || "New Board Post";

      const dataPayload = {
        type: "board_post",
        postId: String(event.params.postId),
        campusId: campusId,
        category: rawCategory,
      };

      const targetPrograms = Array.isArray(post.targetPrograms)
        ? post.targetPrograms
        : [];
      const targetDepartments = Array.isArray(post.targetDepartments)
        ? post.targetDepartments
        : [];
      const targetYears = Array.isArray(post.targetYears)
        ? post.targetYears
        : [];

      const hasTargets =
        targetPrograms.length > 0 ||
        targetDepartments.length > 0 ||
        targetYears.length > 0;

      if (!hasTargets) {
        const sanitizedCampus = campusId.replace(/[^a-zA-Z0-9]/g, "_");
        const topic = `campus_${sanitizedCampus}_cat_${safeCategory}_v2`;
        logger.info("BOARD DEBUG: Broadcasting to category topic", {
          topic,
          rawCategory,
        });

        const response = await getMessaging().send({
          notification: { title, body },
          data: dataPayload,
          android: {
            priority: "high",
            notification: {
              channelId: "campus_board_channel",
              sound: "default",
            },
          },
          topic,
        });

        logger.info("BOARD DEBUG SUCCESS: Category topic accepted", {
          response,
          topic,
        });
        return response;
      }

      // Targeted post -> query campus users matching programme/dept/year,
      // v2.0.0+ AND category enabled (default ON if unset / !== false).
      const usersSnap = await getFirestore()
        .collection("users")
        .where("campusId", "==", campusId)
        .get();

      const tokens = [];
      for (const doc of usersSnap.docs) {
        const u = doc.data();
        if (!u || !u.fcmToken) continue;
        const v2Ok =
          u.boardNotificationsEnabled === true ||
          isVersionAtLeast2(u.appVersion);
        if (!v2Ok) continue;

        const catPrefs = u.notificationCategories;
        if (
          catPrefs &&
          typeof catPrefs === "object" &&
          catPrefs[rawCategory] === false
        ) {
          continue;
        }

        if (
          matchesList(targetPrograms, u.program) &&
          matchesList(targetDepartments, u.department) &&
          matchesList(targetYears, u.year)
        ) {
          tokens.push(u.fcmToken);
        }
      }

      logger.info("BOARD DEBUG: Targeted recipients resolved", {
        matchedTokens: tokens.length,
        targetPrograms,
        targetDepartments,
        targetYears,
      });

      if (tokens.length === 0) return null;

      // FCM sendEachForMulticast supports up to 500 tokens per batch
      const results = [];
      for (let i = 0; i < tokens.length; i += 500) {
        const batch = tokens.slice(i, i + 500);
        const res = await getMessaging().sendEachForMulticast({
          tokens: batch,
          notification: { title, body },
          data: dataPayload,
          android: {
            priority: "high",
            notification: {
              channelId: "campus_board_channel",
              sound: "default",
            },
          },
        });
        results.push({
          successCount: res.successCount,
          failureCount: res.failureCount,
        });
      }

      logger.info("BOARD DEBUG SUCCESS: Targeted multicast complete", {
        results,
      });
      return results;
    } catch (error) {
      logger.error("BOARD DEBUG ERROR DETAILS", {
        message: error.message,
        code: error.code || null,
        stack: error.stack || null,
      });
      throw error;
    }
  }
);

// ==========================================
// 3. NOTIFY WATCHERS WHEN A BOARD POST IS UPDATED
// ==========================================

exports.notifyBoardPostUpdate = onDocumentCreated(
  "board_posts/{postId}/updates/{updateId}",
  async (event) => {
    try {
      if (!event.data) return null;
      const update = event.data.data();
      const postId = String(event.params.postId);
      if (!update || !postId) return null;

      const CATEGORY_LABELS = {
        general: "General",
        announcements: "Announcements",
        academics: "Academics",
        events: "Events",
        placements: "Placements",
        administration: "Administration",
        research: "Research",
        sports: "Sports",
        culturals: "Culturals",
        exams: "Exams",
        lost_found: "Lost & Found",
      };
      const rawCat = String(update.category || "general").trim();
      const catLabel = CATEGORY_LABELS[rawCat] || rawCat;

      const watchersSnap = await getFirestore()
        .collection("users")
        .where("watchedBoardPosts", "array-contains", postId)
        .get();

      const tokens = [];
      for (const doc of watchersSnap.docs) {
        if (doc.id === update.postedBy) continue;
        const u = doc.data();
        if (u && u.fcmToken) tokens.push(u.fcmToken);
      }
      if (tokens.length === 0) return null;

      const title = `${catLabel} Update`;
      const body = `${update.postTitle || "Board Post"}: ${update.content || ""}`;

      for (let i = 0; i < tokens.length; i += 500) {
        await getMessaging().sendEachForMulticast({
          tokens: tokens.slice(i, i + 500),
          notification: { title, body },
          data: {
            type: "board_post",
            postId,
            campusId: String(update.campusId || ""),
            category: rawCat,
          },
          android: {
            priority: "high",
            notification: {
              channelId: "campus_board_channel",
              sound: "default",
            },
          },
        });
      }
      return { notified: tokens.length };
    } catch (e) {
      logger.error("notifyBoardPostUpdate failed", { message: e.message });
      return null;
    }
  }
);

// ==========================================
// 4. NOTIFY POST OWNER ON NEW BOARD COMMENT & SYNC COUNT
// ==========================================

exports.notifyBoardComment = onDocumentCreated(
  "board_posts/{postId}/comments/{commentId}",
  async (event) => {
    try {
      if (!event.data) return null;
      const comment = event.data.data();
      const postId = String(event.params.postId);
      if (!comment || !postId) return null;

      const db = getFirestore();
      const postRef = db.collection("board_posts").doc(postId);

      // Keep commentsCount authoritative even if client lacks update permission
      try {
        const countSnap = await postRef.collection("comments").count().get();
        await postRef.update({ commentsCount: countSnap.data().count });
      } catch (_) {}

      const ownerUid = String(comment.postOwnerUid || "").trim();
      if (!ownerUid || ownerUid === comment.uid) return null;

      const ownerDoc = await db.collection("users").doc(ownerUid).get();
      const ownerData = ownerDoc.data();
      if (!ownerData || !ownerData.fcmToken) return null;

      await getMessaging().send({
        token: ownerData.fcmToken,
        notification: {
          title: `${comment.postTitle || "Campus Board"}`,
          body: `${comment.authorName || "Someone"}: ${comment.text || ""}`,
        },
        data: {
          type: "board_post",
          postId,
          campusId: String(comment.campusId || ""),
        },
        android: {
          priority: "high",
          notification: {
            channelId: "campus_board_channel",
            sound: "default",
          },
        },
      });
      return { notifiedOwner: ownerUid };
    } catch (e) {
      logger.error("notifyBoardComment failed", { message: e.message });
      return null;
    }
  }
);

// ==========================================
// 5. KEEP CAMPUS STUDENT COUNT IN SYNC
// ==========================================

exports.syncCampusStudentCount = onDocumentWritten(
  "users/{userId}",
  async (event) => {
    const beforeCid = String(event.data?.before?.data()?.campusId || "").trim();
    const afterCid = String(event.data?.after?.data()?.campusId || "").trim();
    if (beforeCid === afterCid) return null;

    const db = getFirestore();
    const affected = new Set([beforeCid, afterCid].filter(Boolean));

    for (const cid of affected) {
      try {
        const snap = await db
          .collection("users")
          .where("campusId", "==", cid)
          .count()
          .get();
        await db
          .collection("campuses")
          .doc(cid)
          .set({ studentCount: snap.data().count }, { merge: true });
      } catch (e) {
        logger.error("syncCampusStudentCount failed", {
          campusId: cid,
          message: e.message,
        });
      }
    }
    return null;
  }
);

// ==========================================
// 6. NOTIFY NEW ANONYMOUS CONFESSION (NO CONTENT IN NOTIFICATION)
// ==========================================

exports.notifyNewConfession = onDocumentCreated(
  "confessions/{confessionId}",
  async (event) => {
    try {
      if (!event.data) return null;
      const confession = event.data.data();
      if (!confession || !confession.campusId || confession.isActive === false) {
        return null;
      }

      const campusId = String(confession.campusId);
      const sanitizedCampus = campusId.replace(/[^a-zA-Z0-9]/g, "_");
      const topic = `campus_${sanitizedCampus}_confessions_v2`;

      // Privacy-safe payload: intentionally omits confession text & author UID.
      const message = {
        notification: {
          title: "New Anonymous Confession",
          body: "Someone posted a new confession on your campus. Tap to open.",
        },
        data: {
          type: "confession",
          confessionId: String(event.params.confessionId),
          campusId,
        },
        android: {
          priority: "high",
          notification: {
            channelId: "confession_channel",
            sound: "default",
          },
        },
        topic,
      };

      return await getMessaging().send(message);
    } catch (e) {
      logger.error("notifyNewConfession failed", { message: e.message });
      return null;
    }
  }
);
