import { createClient } from "jsr:@supabase/supabase-js@2";
import webpush from "npm:web-push@3.6.7";

const supabaseUrl = Deno.env.get("SUPABASE_URL");
const configuredSecretKeys = Deno.env.get("SUPABASE_SECRET_KEYS");
let defaultSecretKey = "";
if (configuredSecretKeys) {
  try {
    defaultSecretKey = JSON.parse(configuredSecretKeys).default || "";
  } catch {
    throw new Error("SUPABASE_SECRET_KEYS is not valid JSON.");
  }
}
const serviceRoleKey = defaultSecretKey
  || Deno.env.get("SUPABASE_SECRET_KEY")
  || Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const vapidPublicKey = Deno.env.get("VAPID_PUBLIC_KEY");
const vapidPrivateKey = Deno.env.get("VAPID_PRIVATE_KEY");
const vapidSubject = Deno.env.get("VAPID_SUBJECT");

if (!supabaseUrl || !serviceRoleKey) {
  throw new Error("Missing Supabase service configuration.");
}
if (!vapidPublicKey || !vapidPrivateKey || !vapidSubject) {
  throw new Error("Missing VAPID configuration.");
}

webpush.setVapidDetails(vapidSubject, vapidPublicKey, vapidPrivateKey);

const supabase = createClient(supabaseUrl, serviceRoleKey, {
  auth: { autoRefreshToken: false, persistSession: false },
});

Deno.serve(async (request) => {
  if (request.method !== "POST") {
    return Response.json({ error: "Method not allowed." }, { status: 405 });
  }
  if (request.headers.get("apikey") !== serviceRoleKey) {
    return Response.json({ error: "Forbidden." }, { status: 403 });
  }

  const { error: reminderError } = await supabase.rpc(
    "enqueue_due_reading_reminders",
  );
  if (reminderError) {
    console.error("Could not enqueue due reading reminders:", reminderError);
    return Response.json({ error: "Could not enqueue reminders." }, {
      status: 500,
    });
  }

  const { data: notifications, error: claimError } = await supabase.rpc(
    "claim_push_notifications",
    { p_limit: 50 },
  );
  if (claimError) {
    console.error("Could not claim push notifications:", claimError);
    return Response.json({ error: "Could not claim notifications." }, {
      status: 500,
    });
  }

  let processed = 0;
  for (const notification of notifications ?? []) {
    const subscriptionQuery = supabase
      .from("push_subscriptions")
      .select("endpoint,subscription")
      .eq("user_id", notification.user_id);

    if (notification.kind === "comment") {
      subscriptionQuery.eq("comments_enabled", true);
    }

    const { data: subscriptions, error: subscriptionError } =
      await subscriptionQuery;
    if (subscriptionError) {
      await retryNotification(notification, subscriptionError.message);
      continue;
    }

    if (!subscriptions?.length) {
      await markNotificationComplete(notification.id);
      processed += 1;
      continue;
    }

    let delivered = false;
    const failures: string[] = [];
    for (const subscription of subscriptions) {
      try {
        await webpush.sendNotification(
          subscription.subscription,
          JSON.stringify({
            title: notification.title,
            body: notification.body,
            path: notification.path,
          }),
          { TTL: 3600 },
        );
        delivered = true;
      } catch (error) {
        const statusCode = Number((error as { statusCode?: number }).statusCode);
        if (statusCode === 404 || statusCode === 410) {
          const { error: deleteError } = await supabase
            .from("push_subscriptions")
            .delete()
            .eq("endpoint", subscription.endpoint);
          if (deleteError) failures.push(deleteError.message);
        } else {
          failures.push(error instanceof Error ? error.message : String(error));
        }
      }
    }

    if (delivered || failures.length === 0) {
      await markNotificationComplete(notification.id);
      processed += 1;
    } else {
      await retryNotification(notification, failures.join("; "));
    }
  }

  return Response.json({ processed });
});

async function markNotificationComplete(id: number) {
  const { error } = await supabase
    .from("push_notification_queue")
    .update({ sent_at: new Date().toISOString(), claimed_until: null })
    .eq("id", id);
  if (error) console.error("Could not complete push notification:", error);
}

async function retryNotification(
  notification: { id: number; attempts: number },
  message: string,
) {
  const exhausted = notification.attempts >= 8;
  const { error } = await supabase
    .from("push_notification_queue")
    .update({
      claimed_until: null,
      last_error: message.slice(0, 1000),
      ...(exhausted ? { sent_at: new Date().toISOString() } : {}),
    })
    .eq("id", notification.id);
  if (error) console.error("Could not retry push notification:", error);
}
