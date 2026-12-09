// C interface of streamtube-ios-core (ios/core/src/lib.rs).
// Each function returns a JSON string {"ok": ...} or {"error": "..."}
// that the caller frees with st_free.
#pragma once

#include <stdint.h>

char *st_search(const char *query);
char *st_playback(const char *video_id);
void st_free(char *s);
char *st_watch(const char *video_id);

// Captions and audio tracks. st_playback's "captions" are the video's caption tracks;
// st_captions fetches one (its "url") as cues [{"start", "end", "text"}] in seconds.
char *st_captions(const char *url);
// The audio renditions of st_playback's hls_url, with YouTube's role for each
// ("original", "dubbed", ...): [{"name", "label", "lang", "id", "role"}].
char *st_audio_tracks(const char *hls_url);

// Content language (hl, e.g. "sv") and region (gl, e.g. "SE") of every later call.
void st_set_locale(const char *hl, const char *gl);

// IPv4 only and the proxy of every later call (Settings > Network), as JSON:
// {"ipv4_only": bool, "proxy_type": "none" | "http" | "socks", "proxy_host": "...",
// "proxy_port": 0-65535}. {"ok": null}, or an error for JSON that isn't that.
char *st_set_network(const char *json);

// A page of comments or replies: the watch page's comments_token, a page's
// continuation or a comment's replies_token. With an access token (else NULL) as
// the account: its reactions and the commands to react, reply and post.
char *st_comments(const char *token, const char *access_token);
// A comment's like/unlike/dislike/undislike actions (a JSON array): {"ok": null}.
char *st_comment_react(const char *access_token, const char *actions_json);
// Posts a comment (create_params) or, reply != 0, a reply (reply_params): {"ok": CommentPage}.
char *st_comment_post(const char *access_token, const char *params, const char *text, int reply);

// Shorts feed; token is NULL for the first page, then the returned continuation.
char *st_shorts(const char *token);

// Sign-in (TV device code). The core keeps no state: the app keeps the refresh
// token and passes an access token to the signed-in calls below.
char *st_login_start(void);
char *st_login_poll(const char *device_code);
char *st_refresh(const char *refresh_token); // {"error": "revoked"} once the grant is gone
char *st_account(const char *access_token);

// The signed-in account's feeds and playlists.
char *st_home(const char *access_token);
char *st_subscriptions(const char *access_token);
char *st_continue(const char *access_token, const char *token);
char *st_playlists(const char *access_token);
char *st_playlist(const char *access_token, const char *playlist_id);
// kind: "like", "dislike" or "removelike"
char *st_rate(const char *access_token, const char *video_id, const char *kind);
char *st_history(const char *access_token);
// The history's later pages: like st_continue, and its videos stay removable.
char *st_history_continue(const char *access_token, const char *token);
// Removes a video from the account's watch history; it must be on a history page loaded
// since launch (st_history / st_history_continue keep each video's removal token).
char *st_history_remove(const char *access_token, const char *video_id);
// Removes videos (video_ids: JSON array of ids) from one of the account's playlists, "WL" too.
char *st_playlist_remove(const char *access_token, const char *playlist_id, const char *video_ids);
// Adds a video to one of the account's playlists, "WL" too.
char *st_playlist_add(const char *access_token, const char *playlist_id, const char *video_id);
// "Save video to...": the account's playlists with whether each holds the video,
// [{"id", "title", "contains"}] (empty when YouTube sends the TV client none).
char *st_save_options(const char *access_token, const char *video_id);
// Watch later as a toggle: {"ok": true} when saved, false when taken out.
char *st_watch_later(const char *access_token, const char *video_id);
// A new private playlist with the video in it: {"ok": "<playlist id>"}.
char *st_playlist_create(const char *access_token, const char *title, const char *video_id);

// A channel's page: st_channel gives the header ("id", "name", "handle", "avatar",
// "banner", "subscribers", "video_count", "description"), the tabs [{"title", "kind",
// "params"}] and the Home tab ("featured", "shelves"); st_channel_tab loads a tab by its
// params, st_channel_continue its next page (the channel's id, name and avatar go on the
// cards that don't name their channel): {"videos", "playlists", "channels", "continuation"}.
char *st_channel(const char *channel_id);
char *st_channel_tab(const char *channel_id, const char *params);
char *st_channel_continue(const char *token, const char *channel_id, const char *name, const char *avatar);
// A channel by its exact name: {"ok": {"id", "name", "avatar", "subscribers"}} or {"ok": null}.
char *st_channel_lookup(const char *name);
// A public playlist signed out (PlaylistPage), and its next page (Feed).
char *st_public_playlist(const char *playlist_id);
char *st_public_playlist_continue(const char *token);
// The account's subscription to a channel: {"ok": true | false | null (unknown)}, and
// subscribing (on != 0) or unsubscribing: {"ok": null}.
char *st_subscribed(const char *access_token, const char *channel_id);
char *st_subscribe(const char *access_token, const char *channel_id, int on);

// Watch history reporting: start gives a tracker (JSON) to pass to each report;
// report is {"cmt", "st", "playing", "rt", "last"}.
char *st_track_start(const char *access_token, const char *video_id, double position, double len);
char *st_track_report(const char *access_token, const char *tracker, const char *report);

// Downloads: what a video can be downloaded as (H.264 qualities and the M4A), then a
// job that saves its video and audio streams as files in dir, polled for progress.
char *st_download_info(const char *video_id);
// height: the wanted quality (the closest lower one is used); audio_only: non-zero for the M4A only
char *st_download_start(const char *video_id, int32_t height, int32_t audio_only, const char *dir);
char *st_download_progress(uint64_t job);
// stops a running job (its files are deleted) or forgets a finished one
char *st_download_cancel(uint64_t job);
