// C interface of streamtube-ios-core (ios/core/src/lib.rs).
// Each function returns a JSON string {"ok": ...} or {"error": "..."}
// that the caller frees with st_free.
#pragma once

char *st_search(const char *query);
char *st_playback(const char *video_id);
void st_free(char *s);
char *st_watch(const char *video_id);

// A page of comments or replies: the watch page's comments_token, a page's
// continuation or a comment's replies_token.
char *st_comments(const char *token);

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

// Watch history reporting: start gives a tracker (JSON) to pass to each report;
// report is {"cmt", "st", "playing", "rt", "last"}.
char *st_track_start(const char *access_token, const char *video_id, double position, double len);
char *st_track_report(const char *access_token, const char *tracker, const char *report);
