// Odin bindings for the marmot-c ABI (mdk PR #1929).
//
// Hand-written subset of vendor/mdk/crates/marmot-c/output/include/marmot.h,
// grown as the UI needs more surface. Ownership rules (see the header):
// every fallible call returns Status; root-returned pointers are freed
// only with their matching *_free; input strings/arrays are borrowed.
package marmot

import "base:runtime"
import "core:debug/trace"
import "core:fmt"
import "core:hash"
import "core:slice"
import "core:sync"

@(private = "file")
MARMOT_ARCHIVE ::
	"../vendor/mdk/crates/marmot-c/output/lib/libmarmot_c.a" when #config(WN_TARGET, "") ==
	"" else "../build/cross/" +
	#config(WN_TARGET, "") +
	"/libmarmot_c.a"

when #config(WN_RELOAD, false) {
	// Rust's thread-local destructors keep its library mapped. Share one
	// runtime library so unloading app code does not retain each generation.
	foreign import lib "../build/libmarmot-dev.so"
} else when ODIN_OS == .Windows {
	foreign import lib {MARMOT_ARCHIVE, "system:ws2_32", "system:bcrypt", "system:ntdll", "system:userenv", "system:advapi32", "system:secur32", "system:crypt32"}
} else when ODIN_OS == .Darwin {
	foreign import lib {MARMOT_ARCHIVE, "system:Security.framework", "system:CoreFoundation.framework", "system:SystemConfiguration.framework"}
	foreign import system "system:System"
	foreign system {
		@(private = "file")
		backtrace_symbols_fd :: proc "c" (frames: [^]trace.Capture_Entry, count, fd: i32) ---
	}
} else when ODIN_OS == .OpenBSD {
	// dlopen lives in libc; Rust's std unwinds through libc++abi here.
	foreign import lib {MARMOT_ARCHIVE, "system:m", "system:pthread", "system:c++abi"}
} else {
	foreign import lib {MARMOT_ARCHIVE, "system:m", "system:pthread", "system:dl"}
}

// Mirrors `enum MarmotStatus`. 1-9 are binding-level failures; 10+
// mirror the runtime's typed error variants one-to-one.
Status :: enum i32 {
	OK                                           = 0,
	NULL_POINTER                                 = 1,
	INVALID_UTF8                                 = 2,
	PANIC_CAUGHT                                 = 3,
	TIMEOUT                                      = 4,
	CLOSED                                       = 5,
	DUPLICATE_IDENTITY                           = 10,
	UNKNOWN_ACCOUNT                              = 11,
	UNKNOWN_GROUP                                = 12,
	INVALID_HEX                                  = 13,
	INVALID_IDENTITY                             = 14,
	MISSING_KEY_PACKAGE                          = 15,
	PUBLISH                                      = 16,
	TRANSPORT_CLOSED                             = 17,
	RUNTIME_STOPPING                             = 18,
	NOT_GROUP_ADMIN                              = 19,
	ADMIN_CANNOT_SELF_REMOVE                     = 20,
	WOULD_REMOVE_LAST_ADMIN                      = 21,
	MEMBER_NOT_IN_GROUP                          = 22,
	ALREADY_ADMIN                                = 23,
	NOT_ADMIN                                    = 24,
	STORAGE_BUSY                                 = 25,
	SECRET_NOT_FOUND                             = 26,
	KEYSTORE_UNAVAILABLE                         = 27,
	EMPTY_PASSPHRASE                             = 28,
	ENCRYPTION_FAILED                            = 29,
	IO                                           = 30,
	RUNTIME                                      = 31,
	EXTERNAL_SIGNER_UNAVAILABLE                  = 32,
	EXTERNAL_SIGNER_MISMATCH                     = 33,
	EXTERNAL_SIGNER_REJECTED                     = 34,
	INVALID_GROUP_MEMBERSHIP_PAGE                = 35,
	GROUP_HYDRATION_PENDING                      = 36,
	INVALID_CHAT_PIN                             = 37,
	INVALID_MESSAGE_DRAFT                        = 38,
	INVALID_MEDIA_REFERENCE                      = 39,
	INVALID_KEY_PACKAGE_EVENT                    = 40,
	FOLLOW_LIST_UNAVAILABLE                      = 41,
	RUNTIME_BUSY                                 = 42,
	ACCOUNT_SESSION_BUSY                         = 43,
	ACCOUNT_SETUP_RECOVERY_REQUIRED              = 44,
	ACCOUNT_SETUP_RETRY_REQUIRED                 = 45,
	ACCOUNT_SETUP_RESET_NOT_APPLICABLE           = 46,
	ACCOUNT_SETUP_KEY_PACKAGE_RECOVERY_AVAILABLE = 47,
	ACCOUNT_CATCH_UP                             = 48,
	LEAVE_ALREADY_REQUESTED                      = 49,
	DISBANDING_UNSUPPORTED_MEMBERS               = 50,
	DISBANDING_NOT_ENABLED                       = 51,
	GROUP_DISBANDING                             = 52,
	STORAGE_CLOSED                               = 53,
	GROUP_SEND_QUEUE_FULL                        = 54,
	CREATED_GROUP_PROJECTION_UNAVAILABLE         = 55,
	INVALID_CACHED_IDENTITY_PAGE                 = 56,
	DIRECT_CONVERSATION_INDEX_NOT_READY          = 57,
	GROUP_UNRECOVERABLE_REPAIR_REQUIRED          = 58,
	ACCOUNT_WORKER_BUSY                          = 59,
	ACCOUNT_WORKER_RESPONSE_TIMED_OUT            = 60,
	GROUP_INVITE_NOT_PENDING                     = 61,
	MISSING_MEMBER_INBOX_ROUTE                   = 62,
	GROUP_REMOVED                                = 63,
	ONBOARDING_ACTION_UNAVAILABLE                = 64,
	ONBOARDING_REQUIRED                          = 65,
	CONSENT_REQUIRED                             = 66,
	INVALID_PRODUCT_ANALYTICS_CONFIGURATION      = 67,
	INVALID_PRODUCT_OBSERVATION                  = 68,
	CHAT_PRESENTATION_NOT_READY                  = 69,
	MEDIA_ATTACHMENT_REJECTED                    = 70,
	MEDIA_UNFETCHABLE                            = 71,
	MEDIA_DOWNLOAD_FAILED                        = 72,
	CHAT_WINDOW_INVALID_LIMIT                    = 73,
	CHAT_WINDOW_STALE                            = 74,
	CHAT_WINDOW_ANCHOR_OUTSIDE                   = 75,
	CHAT_WINDOW_CLOSED                           = 76,
	CHAT_WINDOW_QUERY                            = 77,
	USER_BLOCKED                                 = 78,
	BLOCK_LIST_UNAVAILABLE                       = 79,
	BLOCK_PUBLICATION_UNCERTAIN                  = 80,
	CONVERSATION_WINDOW_INVALID_LIMIT            = 81,
	CONVERSATION_WINDOW_STALE                    = 82,
	CONVERSATION_WINDOW_WRONG_GENERATION         = 83,
	CONVERSATION_WINDOW_ANCHOR_OUTSIDE           = 84,
	CONVERSATION_WINDOW_CLOSED                   = 85,
	CONVERSATION_WINDOW_NOT_READY                = 86,
	CONVERSATION_WINDOW_TIMED_OUT                = 87,
	CONVERSATION_WINDOW_INVALID_TARGET           = 88,
	CONVERSATION_WINDOW_QUERY                    = 89,
	CONVERSATION_WINDOW_PRESENTATION             = 90,
	MESSAGE_DRAFT_REVISION_CONFLICT              = 91,
	CONVERSATION_WINDOW_MESSAGE_NOT_RETAINED     = 92,
	ATTACHMENT_MODE_REQUIRED                     = 93,
	ATTACHMENT_ACCOUNT_SIGNED_OUT                = 94,
	INVALID_APP_COMPONENT                        = 95,
	MODERATION_REPORTING_NOT_CONFIGURED          = 96,
	INVALID_MODERATION_REPORT_CONFIG             = 97,
	INVALID_REPORTED_PUBLIC_KEY                  = 98,
	CANNOT_REPORT_SELF                           = 99,
	MODERATION_REPORT_RATE_LIMITED               = 100,
	GROUP_CATCHING_UP                            = 101,
	GROUP_COMMIT_UNDELIVERED                     = 102,
	INVALID_PUBLIC_EVENT_REFERENCES              = 103,
	DIRECTORY_LOOKUP_INCOMPLETE                  = 104,
	INVALID_EDIT_TARGET                          = 105,
	STORAGE_FULL                                 = 106,
	FOLLOW_LIST_TOO_LARGE                        = 107,
	MEDIA_REFERENCE_STALE_EPOCH                  = 108,
	MEDIA_REFERENCE_EPOCH_UNSETTLED              = 109,
	ACCOUNT_DEVICES_ACTIVATION_REFUSED           = 110,
	INVALID_STICKER                              = 111,
	STICKER_NOT_FOUND                            = 112,
	STICKER_NETWORK                              = 113,
	STICKER_IMPORT                               = 114,
	STICKER_IMPORT_UNSUPPORTED                   = 115,
	ACCOUNT_UNLINKED                             = 116,
	GROUP_RECOVERY_UNSETTLED                     = 117,
	GROUP_RECOVERY_SOURCE_MISMATCH               = 118,
	EVENT_TOO_LARGE                              = 119,
	INVALID_CHAT_LIST_QUERY                      = 120,
	INVALID_EMOJI_SET                            = 121,
	EMOJI_SET_NOT_FOUND                          = 122,
	EMOJI_SET_NETWORK                            = 123,
	EMOJI_IMAGE_TOO_LARGE                        = 124,
	EMOJI_IMAGE_UNSUPPORTED                      = 125,
	EMOJI_SET_LIMIT                              = 126,
	EMOJI_SET_CHANGED                            = 127,
	EMOJI_SET_INSTALL_CANCELLED                  = 128,
	LEAVE_NOT_BLOCKED                            = 129,
	CREATED_GROUP_MEMBER_REPORT_UNAVAILABLE      = 130,
	GROUP_COMMIT_PENDING                         = 131,
	REACTION_NOT_FOUND                           = 132,
	NO_USABLE_RELAY                              = 133,
	INCOMPATIBLE_KEY_PACKAGE                     = 134,
	RELAY_CHECK_RUNNING                          = 135,
	RATCHET_TREE_BLOB_UPLOAD_FAILED              = 136,
	EXTERNAL_SIGNER_UNANSWERED                   = 137,
	PEER_PQ_KEY_UNCONFIRMED                      = 138,
	NIP46_ACCOUNT_BOUND                          = 143,
	NIP46_CLIENT_KEY_IN_USE                      = 144,
	// A device-group call was refused; last_error is exactly the reason code.
	REFUSED                                      = 145,
}

// Opaque runtime handle.
Client :: struct {}
Nip46_Session :: struct {}
Deployment :: struct {}
Chat_List_Draft_Version :: struct {}

// A NIP-5F signer daemon on this machine (Din's nostrd, Amber Desktop).
// The strings are borrowed for the call; secret is nil unless the signer
// issued one at an earlier approval.
Local_Signer_Config :: struct {
	socket_path: cstring,
	client_name: cstring,
	secret:      cstring,
}
#assert(size_of(Local_Signer_Config) == 24)

// The account a local signer approved. secret is nil unless the signer
// issued a new one. Free with local_signer_identity_free.
Local_Signer_Identity :: struct {
	public_key_hex: cstring,
	secret:         cstring,
}
#assert(size_of(Local_Signer_Identity) == 16)

// Host-supplied storage for account signing keys, passed to
// Client_Options.store instead of letting marmot use the
// platform keychain. The signing key crosses as secret-key hex; an
// account is identified by its label plus account_id_hex.
//
// The callbacks run on the runtime's worker threads and may run
// concurrently; they must not call any marmot_* function on the same
// client (the account home holds its mutation lock across the call) and
// must not unwind. The struct is copied at construction; user_data must
// outlive the client.
Secret_Store_Status :: enum u32 {
	OK,
	NOT_FOUND, // no credential for this account (load_secret only)
	UNAVAILABLE, // store exists but is unreachable now (locked vault)
	FAILED,
}

Secret_Store :: struct {
	user_data:                 rawptr,
	// Write nonzero to out_present when a credential exists.
	has_secret_for_label:      proc "c" (
		user_data: rawptr,
		key: cstring,
		out_present: ^u8,
	) -> Secret_Store_Status,
	has_secret_for_account_id: proc "c" (
		user_data: rawptr,
		key: cstring,
		out_present: ^u8,
	) -> Secret_Store_Status,
	write_secret:              proc "c" (
		user_data: rawptr,
		label: cstring,
		account_id_hex: cstring,
		secret_key_hex: cstring,
	) -> Secret_Store_Status,
	// Writes a NUL-terminated hex string the library copies and returns
	// to free_secret.
	load_secret:               proc "c" (
		user_data: rawptr,
		label: cstring,
		account_id_hex: cstring,
		out_secret_key_hex: ^cstring,
	) -> Secret_Store_Status,
	remove_secret:             proc "c" (
		user_data: rawptr,
		label: cstring,
		account_id_hex: cstring,
	) -> Secret_Store_Status,
	free_secret:               proc "c" (user_data: rawptr, secret_key_hex: cstring),
	// Optional; fires when the last runtime reference is released.
	destroy:                   proc "c" (user_data: rawptr),
}

// C ABI: MarmotRelayPolicy. ALLOW_LOOPBACK still uses MDK's dial safety policy.
Relay_Policy :: enum u32 {
	PUBLIC_ONLY,
	ALLOW_LOOPBACK,
	ALLOW_LOOPBACK_RELAYS_AND_BLOBS,
}

// Borrowed during construction; zero fields preserve MDK's native defaults.
Client_Options :: struct {
	relay_policy:                      Relay_Policy,
	cursor_persistence:                u32,
	client_name:                       cstring,
	store:                             ^Secret_Store,
	attachment_acquisition_mode:       u32,
	device_platform:                   cstring,
	disable_public_avatar_acquisition: u8,
}

#assert(offset_of(Client_Options, store) == 16)
#assert(offset_of(Client_Options, disable_public_avatar_acquisition) == 40)
#assert(size_of(Client_Options) == 48)

// Opaque subscription handle; free before the client that created it.
Chat_List_Subscription :: struct {}
Timeline_Subscription :: struct {}

// Opaque handle for the runtime-event firehose.
Events_Subscription :: struct {}

Runtime_Event_Tag :: enum i32 {
	Group_Joined,
	Group_State_Updated,
	Message_Received,
	Projection_Updated,
	Group_Event,
	Account_Error,
	Welcome_Delivery_Pending,
	Invite_Delivery_Changed,
	Epoch_Stall_Escalated,
	Group_Change_Superseded,
	History_Notices_Changed,
	Linked_Devices_Changed,
	Key_Package_Refresh_Overdue_Changed,
	Unrecognized_Sign_Ins_Changed,
	Compromise_Warning_Changed,
	Peer_Pq_Key_Alerts_Changed,
	Device_Link_Changed,
	Recovery_Status_Changed,
	Device_Unlinked,
	Chat_History_Imports_Changed,
	Relay_Health_Changed,
}

@(private = "file")
Account_Event_Prefix :: struct {
	account, label: cstring,
}

// Borrowed prefix view of MarmotEvent. Only read fields selected by tag;
// the runtime owns the full union and event_free releases it.
Runtime_Event :: struct {
	tag:  Runtime_Event_Tag,
	body: struct #raw_union {
		account: Account_Event_Prefix,
		group:   struct {
			account, label, group: cstring,
		},
		message: struct {
			account, label, message, group: cstring,
		},
	},
}

#assert(offset_of(Runtime_Event, body) == 8)
#assert(offset_of(Account_Event_Prefix, account) == 0)
#assert(offset_of(Account_Event_Prefix, label) == 8)

Self_Membership :: enum i32 {
	MEMBER,
	LEFT,
	REMOVED,
	DEVICE_REMOVED,
}

Group_Lifecycle_State :: enum i32 {
	STABLE,
	PENDING_PUBLISH,
	MERGING,
	RECOVERING,
	UNRECOVERABLE,
	DISBANDED,
	REINITIALIZED,
}

Chat_Conversation_Kind :: enum i32 {
	UNKNOWN,
	DIRECT,
	GROUP,
}

// Prefix of the repr(C) request. Chat-list and management rows own
// their requests; only standalone command results need a separate free.
Disband_Request :: struct {
	tag: enum i32 {Pending, Failed},
}

// Exact kind-9 sticker reference, also borrowed by fetch_sticker_asset.
Sticker_Ref :: struct {
	pack_coordinate, shortcode, plaintext_sha256: cstring,
}

// One sticker in a pack projection.
Sticker :: struct {
	pack_coordinate, shortcode, url, plaintext_sha256, mime: cstring,
	has_width:                                               bool,
	width:                                                   u32,
	has_height:                                              bool,
	height:                                                  u32,
	alt, emoji:                                              cstring,
}

Sticker_Pack :: struct {
	coordinate, author_pubkey_hex, identifier, event_id_hex: cstring,
	created_at:                                              u64,
	title, description:                                      cstring,
	cover:                                                   ^Sticker,
	stickers:                                                [^]Sticker,
	stickers_len:                                            uint,
	license:                                                 cstring,
	installed:                                               bool,
}

Sticker_Pack_List :: struct {
	items: [^]Sticker_Pack,
	len:   uint,
}

Sticker_Asset :: struct {
	sticker:   Sticker,
	bytes:     [^]u8,
	bytes_len: uint,
}

Sticker_Sync_Result :: struct {
	discovered, updated, installed, pending_operations: u32,
}

History_Import_Source :: struct {
	device_slot_id_hex, device_label: cstring,
}

Backup_History_Source :: struct {
	recovery_public_key_hex, backup_id_hex, head_sha256_hex: cstring,
	written_at:                                              u64,
}

History_Import_Provenance :: struct {
	tag:  enum i32 {
		DEVICE,
		BACKUP,
	},
	body: struct #raw_union {
		device: struct {
			device_slot_id_hex: cstring,
		},
		backup: struct {
			source: Backup_History_Source,
		},
	},
}

#assert(size_of(History_Import_Source) == 16)
#assert(size_of(Backup_History_Source) == 32)
#assert(size_of(History_Import_Provenance) == 40)
#assert(offset_of(History_Import_Provenance, body) == 8)

Chat_List_Avatar :: struct {
	image_hash_hex:       cstring,
	image_key_hex:        cstring,
	image_nonce_hex:      cstring,
	image_upload_key_hex: cstring,
	media_type:           cstring,
}

Delivery_State :: enum i32 {
	NOT_APPLICABLE,
	PENDING,
	DELIVERED,
	FAILED,
}

// Full mirror of MarmotChatListMessagePreview.
Chat_List_Message_Preview :: struct {
	group_system:             ^Group_System_Event,
	message_id_hex:           cstring,
	sender:                   cstring,
	sender_display_name:      cstring,
	plaintext:                cstring,
	content_tokens:           Markdown_Document,
	kind:                     u64,
	sticker:                  ^Sticker_Ref,
	timeline_at:              u64,
	has_retention_seconds:    bool,
	retention_seconds:        u64,
	has_retention_expires_at: bool,
	retention_expires_at:     u64,
	deleted:                  bool,
	deletion_source:          i32,
	has_attachment_kind:      bool,
	attachment_kind:          i32,
	attachment_count:         u32,
	delivery_state:           Delivery_State,
}

#assert(size_of(Chat_List_Message_Preview) == 160)

// Full mirror of MarmotChatListRow.
Chat_List_Row :: struct {
	group_id_hex:                cstring,
	pinned:                      bool,
	has_pinned_position:         bool,
	pinned_position:             u32,
	archived:                    bool,
	pending_confirmation:        bool,
	lifecycle_state:             Group_Lifecycle_State,
	disbanding:                  bool,
	disband_request:             ^Disband_Request,
	title:                       cstring,
	group_name:                  cstring,
	avatar_url:                  cstring,
	avatar:                      ^Chat_List_Avatar,
	last_message:                ^Chat_List_Message_Preview,
	unread_count:                u64,
	has_unread:                  bool,
	manually_marked_unread:      bool,
	unread_mention_count:        u64,
	unread_mention:              bool,
	first_unread_message_id_hex: cstring,
	last_read_message_id_hex:    cstring,
	has_last_read_timeline_at:   bool,
	last_read_timeline_at:       u64,
	conversation_created_at:     u64,
	activity_sort_at:            u64,
	updated_at:                  u64,
	self_membership:             Self_Membership,
	conversation_kind:           Chat_Conversation_Kind,
	muted:                       bool,
	has_muted_until_ms:          bool,
	muted_until_ms:              i64,
	leave_request_pending:       bool,
	has_leave_requested_at_ms:   bool,
	leave_requested_at_ms:       u64,
	leave_blocked:               bool,
}

Group_Management_State :: struct {
	my_account_id_hex:                 cstring,
	is_self_admin:                     bool,
	is_last_admin:                     bool,
	can_invite:                        bool,
	can_leave:                         bool,
	requires_self_demote_before_leave: bool,
	leave_request_pending:             bool,
	has_leave_requested_at_ms:         bool,
	leave_requested_at_ms:             u64,
	lifecycle_state:                   Group_Lifecycle_State,
	disbanding_enabled:                bool,
	disbanding:                        bool,
	can_enable_disbanding:             bool,
	can_disband:                       bool,
	disbanding_blockers:               [^]cstring,
	disbanding_blockers_len:           uint,
	disband_request:                   ^Disband_Request,
	member_actions:                    rawptr,
	member_actions_len:                uint,
	leave_blocked:                     bool,
	can_cancel_leave:                  bool,
	has_disbanding_blockers:           bool,
	own_account_blocks_disbanding:     bool,
}

#assert(size_of(Group_Management_State) == 80)
#assert(offset_of(Group_Management_State, can_cancel_leave) == 73)

// Full mirror of MarmotChatNotificationSettings: a conversation's mute,
// which MDK syncs to the account's linked devices.
Chat_Notification_Settings :: struct {
	account_ref:        cstring,
	account_id_hex:     cstring,
	group_id_hex:       cstring,
	muted:              bool,
	has_muted_until_ms: bool, // unset means muted indefinitely
	muted_until_ms:     i64,
	updated_at_ms:      i64,
	mode:               i32, // MarmotChatNotificationMode
}

#assert(size_of(Chat_Notification_Settings) == 56)

// Selected names and avatars from the runtime, including unnamed DMs.
Presentation_Text :: struct {
	tag:  enum i32 {
		Literal,
		Unnamed_Group,
		Unavailable_Conversation,
	},
	body: struct #raw_union {
		literal:       cstring,
		unnamed_group: struct {
			has_member_count: bool,
			member_count:     u64,
		},
	},
}

Presentation_Source :: enum i32 {
	Group,
	Peer_Profile,
	Peer_Fallback,
	Group_Fallback,
	Unknown_Fallback,
}

Selected_Avatar :: struct {
	tag:  enum i32 {
		Remote_Image,
		Encrypted_Group_Image,
		Placeholder,
	},
	body: struct #raw_union {
		remote:      struct {
			url, cache_key: cstring,
		},
		encrypted:   struct {
			image:     Chat_List_Avatar,
			cache_key: cstring,
		},
		placeholder: struct {
			stable_seed: cstring,
			source:      Presentation_Source,
		},
	},
}

// preview and actions are unread mirrors of MarmotSelectedChatPreview and
// MarmotChatListRowActions, kept for layout.
Presented_Chat_Row :: struct {
	draft_version: ^Chat_List_Draft_Version,
	preview:       struct {
		tag:   i32,
		draft: struct {
			text:                cstring,
			text_truncated:      bool,
			attachment_count:    u64,
			has_attachment_kind: bool,
			attachment_kind:     i32,
		},
	},
	actions:       [10]bool,
	row:           Chat_List_Row,
	presentation:  struct {
		title:                       Presentation_Text,
		avatar:                      Selected_Avatar,
		title_source, avatar_source: Presentation_Source,
		peer_id:                     cstring,
		resolution:                  enum i32 {
			Cached,
			Last_Known,
			Fallback,
		},
	},
	avatar_asset:  rawptr,
}

Presented_Chat_List :: struct {
	rows:     [^]Presented_Chat_Row,
	rows_len: uint,
	version:  struct {
		account_store_epoch:     [^]u8,
		account_store_epoch_len: uint,
		revision:                u64,
	},
}

#assert(size_of(Presentation_Text) == 24)
#assert(size_of(Selected_Avatar) == 56)
#assert(offset_of(Presented_Chat_Row, preview) == 8)
#assert(size_of(Presented_Chat_Row) == 392)
#assert(size_of(Presented_Chat_List) == 40)

Send_Accept_Disposition :: enum i32 {
	PUBLISHED,
	ACCEPTED_PENDING,
	COMPLETION_UNKNOWN = 2,
}

Send_Maintenance_Disposition :: enum i32 {
	READY,
	POST_JOIN_ROTATION_PENDING_RETRYABLE,
}

Send_Summary :: struct {
	published:               u32,
	message_ids:             [^]cstring,
	message_ids_len:         uint,
	accept_disposition:      Send_Accept_Disposition,
	maintenance_disposition: Send_Maintenance_Disposition,
}

// Read only the leading summary. The native root owns the unread tail.
Group_Mutation_Result :: struct {
	summary: Send_Summary,
}

#assert(size_of(Send_Summary) == 32)
#assert(offset_of(Group_Mutation_Result, summary) == 0)

// Per-account KeyPackage resolution. Create and invite proceed with the
// accounts that resolved and report every requested account in order.
Member_Resolution_Status :: enum i32 {
	SELECTED,
	MISSING_KEY_PACKAGE,
	OBSOLETE_KEY_PACKAGE,
	INVALID_KEY_PACKAGE,
	INCOMPATIBLE_KEY_PACKAGE,
	MISSING_INBOX_ROUTE,
	INCOMPLETE,
}

Member_Resolution_Outcome :: struct {
	account_id_hex:        cstring,
	status:                Member_Resolution_Status,
	selected_device_count: u32,
}

// group_id_hex is NULL when no requested account could be added.
Group_Creation_Result :: struct {
	group_id_hex:        cstring,
	member_outcomes:     [^]Member_Resolution_Outcome,
	member_outcomes_len: uint,
}

Direct_Conversation_Options :: struct {
	disappearing_message_secs: u64,
}

Initial_Group_Image :: struct {
	plaintext:     [^]u8,
	plaintext_len: uint,
	media_type:    cstring,
	source_url:    cstring,
	dim:           cstring,
	thumbhash:     cstring,
}

Create_Group_Options :: struct {
	description:               cstring,
	initial_image:             ^Initial_Group_Image,
	disappearing_message_secs: u64,
}

// summary is NULL when no requested account could be invited.
Invite_Members_Result :: struct {
	summary:             ^Send_Summary,
	member_outcomes:     [^]Member_Resolution_Outcome,
	member_outcomes_len: uint,
}

Markdown_Inline_Tag :: enum i32 {
	TEXT,
	SOFT_BREAK,
	HARD_BREAK,
	CODE,
	EMPH,
	STRONG,
	STRIKETHROUGH,
	LINK,
	IMAGE,
	AUTOLINK,
	MATH,
	NOSTR_MENTION,
	NOSTR_URI,
	TIMESTAMP,
}

Markdown_Timestamp_Style :: enum i32 {
	SHORT_TIME,
	LONG_TIME,
	SHORT_DATE,
	LONG_DATE,
	SHORT_DATE_TIME,
	LONG_DATE_TIME,
	COMPACT_DATE_TIME,
	COMPACT_DATE_TIME_SECONDS,
	RELATIVE,
}

Markdown_Children :: struct {
	children:     [^]Markdown_Inline,
	children_len: uint,
}

Markdown_Link_Verdict_Tag :: enum i32 {
	INERT,
	IN_APP,
	EXTERNAL,
}

Markdown_Link_Confirmation_Reason :: enum i32 {
	LABEL_NOT_URL,
	LABEL_HIDDEN_CHARACTERS,
	INTERNATIONALIZED_HOST,
	IP_ADDRESS_HOST,
	NON_PUBLIC_HOST,
	USERINFO,
	NON_DEFAULT_PORT,
}

Markdown_Link_Display_Host :: struct {
	ascii, unicode: cstring,
}

Markdown_Link_Verdict :: struct {
	tag:  Markdown_Link_Verdict_Tag,
	body: struct #raw_union {
		in_app:   struct {
			url: cstring,
		},
		external: struct {
			url:                      cstring,
			display_host:             ^Markdown_Link_Display_Host,
			confirmation_reasons:     [^]Markdown_Link_Confirmation_Reason,
			confirmation_reasons_len: uint,
		},
	},
}

Markdown_Link_Body :: struct {
	dest:           cstring,
	title:          cstring, // nullable
	children:       [^]Markdown_Inline,
	children_len:   uint,
	classification: i32,
	verdict:        ^Markdown_Link_Verdict,
}

Markdown_Nostr_Entity :: struct {
	hrp:    i32,
	bech32: cstring,
}

Markdown_Inline :: struct {
	tag:  Markdown_Inline_Tag,
	body: struct #raw_union {
		text:          struct {
			content: cstring,
		},
		code:          struct {
			content: cstring,
		},
		emph:          Markdown_Children,
		strong:        Markdown_Children,
		strikethrough: Markdown_Children,
		link:          Markdown_Link_Body,
		image:         struct {
			dest:           cstring,
			title:          cstring,
			alt:            [^]Markdown_Inline,
			alt_len:        uint,
			classification: i32,
		},
		autolink:      struct {
			url:            cstring,
			kind:           i32,
			classification: i32,
			verdict:        ^Markdown_Link_Verdict,
		},
		math:          struct {
			content: cstring,
		},
		nostr_mention: struct {
			entity: Markdown_Nostr_Entity,
		},
		nostr_uri:     struct {
			entity: Markdown_Nostr_Entity,
		},
		timestamp:     struct {
			unix_seconds: i64,
			style:        Markdown_Timestamp_Style,
		},
	},
}

Markdown_Block_Tag :: enum i32 {
	PARAGRAPH,
	HEADING,
	THEMATIC_BREAK,
	CODE_BLOCK,
	BLOCK_QUOTE,
	LIST_BLOCK,
	TABLE,
	MATH_BLOCK,
}

Markdown_List_Kind :: struct {
	tag:  i32, // 0 = bullet, 1 = ordered
	body: struct #raw_union {
		bullet:  struct {
			marker: cstring,
		},
		ordered: struct {
			start:     u32,
			delimiter: cstring,
		},
	},
}

Markdown_List_Item :: struct {
	blocks:                 [^]Markdown_Block,
	blocks_len:             uint,
	has_checked:            bool, // task-list state
	checked:                bool,
	blank_lines_before:     ^u8,
	blank_lines_before_len: uint,
}

Markdown_Inlines :: struct {
	inlines:     [^]Markdown_Inline,
	inlines_len: uint,
}

Markdown_Alignment :: enum i32 {
	None,
	Left,
	Center,
	Right,
}

Markdown_Table_Cell :: struct {
	inlines:     [^]Markdown_Inline,
	inlines_len: uint,
}

Markdown_Table_Row :: struct {
	cells:     [^]Markdown_Table_Cell,
	cells_len: uint,
}

Markdown_Block :: struct {
	tag:  Markdown_Block_Tag,
	body: struct #raw_union {
		paragraph:   Markdown_Inlines,
		heading:     struct {
			level:       u8,
			inlines:     [^]Markdown_Inline,
			inlines_len: uint,
		},
		code_block:  struct {
			kind:    i32,
			info:    cstring,
			content: cstring,
		},
		block_quote: struct {
			blocks:                 [^]Markdown_Block,
			blocks_len:             uint,
			blank_lines_before:     ^u8,
			blank_lines_before_len: uint,
		},
		list_block:  struct {
			kind:      Markdown_List_Kind,
			tight:     bool,
			items:     [^]Markdown_List_Item,
			items_len: uint,
		},
		math_block:  struct {
			content: cstring,
		},
		table:       struct {
			alignments:     [^]Markdown_Alignment,
			alignments_len: uint,
			header:         [^]Markdown_Table_Cell,
			header_len:     uint,
			rows:           [^]Markdown_Table_Row,
			rows_len:       uint,
		},
	},
}

Markdown_Document :: struct {
	blocks:                 [^]Markdown_Block,
	blocks_len:             uint,
	truncated:              bool,
	blank_lines_before:     ^u8,
	blank_lines_before_len: uint,
}

// Opaque outputs; freed with their matching free functions.
App_Group_Record :: struct {}
Group_Invite_Decline_Result :: struct {}

Relay_Failure :: struct {
	event_id_hex, reason: cstring,
}

Group_Leave_Failure :: struct {
	group_id_hex, reason: cstring,
}

Local_Cleanup_Report :: struct {
	completed: bool,
	reason:    cstring,
}

Sign_Out_Outcome :: struct {
	key_packages_deleted:     u32,
	key_package_failures:     [^]Relay_Failure,
	key_package_failures_len: uint,
	local_cleanup:            Local_Cleanup_Report,
}

Wipe_Outcome :: struct {
	groups_left:              u32,
	group_leave_failures:     [^]Group_Leave_Failure,
	group_leave_failures_len: uint,
	key_packages_deleted:     u32,
	key_package_failures:     [^]Relay_Failure,
	key_package_failures_len: uint,
	local_cleanup:            Local_Cleanup_Report,
	groups_left_to_siblings:  u32,
	siblings_not_reached:     bool,
}

#assert(size_of(Relay_Failure) == 16)
#assert(size_of(Group_Leave_Failure) == 16)
#assert(size_of(Local_Cleanup_Report) == 16)
#assert(size_of(Sign_Out_Outcome) == 40)
#assert(size_of(Wipe_Outcome) == 72)

// One published relay list; `kind` is its Nostr event kind (10002
// NIP-65, 10050 inbox).
Relay_List :: struct {
	kind:       u64,
	relays:     [^]cstring,
	relays_len: uint,
}

// Which published list an incomplete relay setup is missing.
Missing_Relay_List_Kind :: enum i32 {
	NIP65,
	INBOX,
}

// An account's full relay-list state. Reached by pointer only, freed
// by account_relay_lists_free. Offsets from offsetof() under gcc
// against the vendored marmot.h.
Account_Relay_Lists :: struct {
	complete:             bool,
	missing:              [^]Missing_Relay_List_Kind,
	missing_len:          uint,
	default_relays:       [^]cstring,
	default_relays_len:   uint,
	bootstrap_relays:     [^]cstring,
	bootstrap_relays_len: uint,
	nip65:                Relay_List,
	inbox:                Relay_List,
}

#assert(size_of(Relay_List) == 24)
#assert(offset_of(Account_Relay_Lists, missing) == 8)
#assert(offset_of(Account_Relay_Lists, nip65) == 56)
#assert(offset_of(Account_Relay_Lists, inbox) == 80)
#assert(size_of(Account_Relay_Lists) == 104)

Relay_Endpoint_Policy :: enum i32 {
	Allowed,
	Retired,
	Invalid,
	Unsafe,
}

Relay_Endpoint_Classification :: struct {
	endpoint:            cstring,
	normalized_endpoint: cstring,
	policy:              Relay_Endpoint_Policy,
}

Relay_Endpoint_Classification_List :: struct {
	items: [^]Relay_Endpoint_Classification,
	len:   uint,
}

#assert(offset_of(Relay_Endpoint_Classification, normalized_endpoint) == 8)
#assert(offset_of(Relay_Endpoint_Classification, policy) == 16)
#assert(size_of(Relay_Endpoint_Classification_List) == 16)

// Aggregate relay-pool counters (no per-relay identities).
Relay_Health :: struct {
	sdk_backed:                                  bool,
	total_relays:                                u32,
	initialized:                                 u32,
	pending:                                     u32,
	connecting:                                  u32,
	connected:                                   u32,
	disconnected:                                u32,
	terminated:                                  u32,
	banned:                                      u32,
	sleeping:                                    u32,
	connection_attempts:                         u32,
	connection_successes:                        u32,
	notification_forwarder_running:              bool,
	notification_forwarder_restarts:             u64,
	notification_forwarder_lag_incidents:        u64,
	notification_forwarder_lagged_notifications: u64,
	notification_forwarder_panics:               u64,
	notification_forwarder_unexpected_exits:     u64,
}

User_Profile_Metadata :: struct {
	name:         cstring,
	display_name: cstring,
	about:        cstring,
	picture:      cstring,
	banner:       cstring,
	nip05:        cstring,
	lud16:        cstring,
}

#assert(size_of(User_Profile_Metadata) == 56)

// Identity-directory search: one subscription walks outward from the
// searching account, radius by radius, and streams each step's hits.
User_Search_Subscription :: struct {}

Matched_Field :: enum i32 {
	NAME,
	NIP05,
	DISPLAY_NAME,
	ABOUT,
	NPUB,
	PUBKEY,
}

Match_Quality :: enum i32 {
	EXACT,
	PREFIX,
	CONTAINS,
}

User_Directory_Search_Result :: struct {
	account_id_hex, npub:    cstring,
	radius:                  u8, // social hops from the searcher
	is_followed_by_searcher: bool,
	matched_field:           Matched_Field,
	match_quality:           Match_Quality,
	has_provider_rank:       bool,
	provider_rank:           f64,
	profile:                 ^User_Profile_Metadata, // nullable
}

#assert(size_of(User_Directory_Search_Result) == 48)

User_Search_Update :: struct {
	trigger:             struct {
		tag:  enum i32 {
			RADIUS_STARTED,
			RESULTS_FOUND,
			DISCOVERY_RESULTS_FOUND,
			RADIUS_COMPLETED,
			RADIUS_TIMEOUT,
			RADIUS_TRUNCATED,
			SEARCH_COMPLETED, // terminal: the stream closes next
			ERROR,
			CACHED_RESULTS_FOUND,
		},
		body: struct #raw_union {
			radius:  u8,
			message: cstring, // ERROR
		},
	},
	// Hits new since the previous update, then replacements for earlier
	// hits, keyed by account id.
	new_results:         [^]User_Directory_Search_Result,
	new_results_len:     uint,
	updated_results:     [^]User_Directory_Search_Result,
	updated_results_len: uint,
	total_result_count:  u32,
}

#assert(size_of(User_Search_Update) == 56)

Timeline_Thread_Ref :: struct {
	root_message_id_hex:   cstring,
	parent_message_id_hex: cstring,
}

Thread_Reply_Context :: struct {
	root_message_id_hex: cstring,
	root_author:         cstring,
	parent_author:       cstring,
	root_kind:           u64,
	parent_kind:         u64,
}

#assert(size_of(Thread_Reply_Context) == 40)
#assert(offset_of(Thread_Reply_Context, root_kind) == 24)
#assert(offset_of(Thread_Reply_Context, parent_kind) == 32)

Timeline_Reply_Preview :: struct {
	message_id_hex:           cstring,
	sender:                   cstring,
	plaintext:                cstring,
	content_tokens:           Markdown_Document,
	kind:                     u64,
	sticker:                  ^Sticker_Ref,
	media_json:               cstring,
	media:                    [^]Media_Attachment_Outcome,
	media_len:                uint,
	deleted:                  bool,
	deletion_source:          i32,
	invalidation_status:      cstring,
	thread:                   ^Timeline_Thread_Ref,
	reply_to_message_id_hex:  cstring,
	has_retention_seconds:    bool,
	retention_seconds:        u64,
	has_retention_expires_at: bool,
	retention_expires_at:     u64,
}

#assert(size_of(Timeline_Reply_Preview) == 168)
#assert(offset_of(Timeline_Reply_Preview, media) == 88)
#assert(offset_of(Timeline_Reply_Preview, thread) == 120)
#assert(offset_of(Timeline_Reply_Preview, retention_expires_at) == 160)

Timeline_Reaction_Emoji :: struct {
	emoji:       cstring,
	count:       u32,
	senders:     [^]cstring,
	senders_len: uint,
}

Timeline_User_Reaction :: struct {
	reaction_message_id_hex: cstring,
	target_message_id_hex:   cstring,
	sender:                  cstring,
	emoji:                   cstring,
	reacted_at:              u64,
}

Timeline_Reaction_Summary :: struct {
	by_emoji:           [^]Timeline_Reaction_Emoji,
	by_emoji_len:       uint,
	user_reactions:     [^]Timeline_User_Reaction,
	user_reactions_len: uint,
}

Timeline_Attachment_Type :: enum u32 {
	Any,
	Image,
	Video,
	Audio,
	File,
	Attachment,
}

// Input struct, borrowed by the call. Zero value = account-wide tail.
Timeline_Message_Query :: struct {
	group_id_hex:      cstring,
	search:            cstring,
	has_before:        bool,
	before:            u64,
	before_message_id: cstring,
	has_after:         bool,
	after:             u64,
	after_message_id:  cstring,
	has_limit:         bool,
	limit:             u32,
	sender:            cstring,
	has_since:         bool,
	since:             u64,
	has_until:         bool,
	until:             u64,
	attachment_type:   Timeline_Attachment_Type,
	search_wall_clock: bool, // Global search uses timestamp + message-id cursors.
	cursor_group_id:   cstring, // Account-wide search cursor group tie-breaker.
}

// Mirror of MarmotGroupSystemEvent: parsed view of a kind-1210 group
// system row (member/admin/rename/avatar/retention change). Reached by
// pointer only; freed by timeline_page_free.
Group_System_Event :: struct {
	provenance:                               enum i32 {
		Authenticated_Group_State,
		Member_Authored,
	},
	actor_display_name, subject_display_name: cstring,
	system_type:                              cstring,
	text:                                     cstring, // human-readable fallback
	actor_account_id_hex:                     cstring,
	subject_account_id_hex:                   cstring,
	name:                                     cstring,
	old_name:                                 cstring,
	has_old_retention_seconds:                bool,
	old_retention_seconds:                    u64,
	has_new_retention_seconds:                bool,
	new_retention_seconds:                    u64,
}

// Mirror of MarmotMessageTag: one Nostr tag of the inner app event.
Message_Tag :: struct {
	values:     [^]cstring,
	values_len: uint,
}

Poll_Type :: enum i32 {
	Single_Choice,
	Multiple_Choice,
}

Poll_Option_Result :: struct {
	id:    cstring,
	label: cstring,
	votes: u64,
}

// Borrowed from the owning Timeline_Page, including all nested strings.
Poll_Projection :: struct {
	question:            cstring,
	options:             [^]Poll_Option_Result,
	options_len:         uint,
	poll_type:           Poll_Type,
	participants:        u64,
	local_selection:     [^]cstring,
	local_selection_len: uint,
	creator:             cstring,
	has_ends_at:         bool,
	ends_at:             u64,
	open:                bool,
}

Agent_Item :: struct {
	version:                   u64,
	state:                     enum i32 {
		Running,
		Waiting,
		Done,
		Failed,
		Declined,
		Cancelled,
	},
	title:                     cstring,
	harness:                   cstring,
	item_id:                   cstring,
	seq:                       u64,
	item_type:                 cstring,
	fields_json:               cstring,
	session:                   cstring,
	turn:                      cstring,
	started_by_message_id_hex: cstring,
	settles:                   [^]cstring,
	settles_len:               uint,
	alerts:                    bool,
}

// Full mirror of MarmotTimelineMessageRecord: records are indexed by
// value out of Timeline_Page, so the stride must match C exactly.
Timeline_Message_Record :: struct {
	message_id_hex:                 cstring,
	has_reports:                    bool,
	poll:                           ^Poll_Projection,
	source_message_id_hex:          cstring,
	has_source_epoch:               bool,
	source_epoch:                   u64,
	has_retention_seconds:          bool,
	retention_seconds:              u64,
	has_retention_expires_at:       bool,
	retention_expires_at:           u64,
	direction:                      cstring,
	group_id_hex:                   cstring,
	sender:                         cstring,
	plaintext:                      cstring,
	content_tokens:                 Markdown_Document,
	kind:                           u64,
	sticker:                        ^Sticker_Ref,
	tags:                           [^]Message_Tag,
	tags_len:                       uint,
	timeline_at:                    u64,
	received_at:                    u64,
	reply_to_message_id_hex:        cstring,
	reply_preview:                  ^Timeline_Reply_Preview,
	media_json:                     cstring,
	media:                          [^]Media_Attachment_Outcome,
	media_len:                      uint,
	group_system:                   ^Group_System_Event, // kind-1210 only, else nil
	agent_item:                     ^Agent_Item,
	agent_item_first_event_missing: bool,
	reactions:                      Timeline_Reaction_Summary,
	edit:                           ^Timeline_Edit_Summary,
	deleted:                        bool,
	deletion_source:                i32,
	deleted_by_message_id_hex:      cstring,
	invalidation_status:            cstring,
	recipient_confirmed:            bool,
	client_token:                   cstring,
	imported_from:                  ^History_Import_Source,
	history_import_provenance:      ^History_Import_Provenance,
	thread:                         ^Timeline_Thread_Ref,
	body_quote_preview:             ^Timeline_Reply_Preview, // distinct kind-1111 q target
}

Media_Locator :: struct {
	kind:  cstring,
	value: cstring,
}

// Also a borrowed input to send_media_reference / download_media.
Media_Attachment_Reference :: struct {
	locators:              [^]Media_Locator,
	locators_len:          uint,
	ciphertext_sha256:     cstring,
	plaintext_sha256:      cstring,
	nonce_hex:             cstring,
	file_name:             cstring,
	media_type:            cstring,
	version:               i32, // MarmotEncryptedMediaVersion
	source_epoch:          u64,
	// Nullable local upload branch identity; preserve unchanged when sending.
	source_epoch_identity: cstring,
	dim:                   cstring,
	thumbhash:             cstring,
	display_name:          cstring, // output only; use for display, not file_name
}

Media_Rejection_Kind :: enum i32 {
	INVALID_STRUCTURE,
	UNSUPPORTED_FORMAT,
	MISSING_FIELD,
	DUPLICATE_FIELD,
	MALFORMED_FIELD,
}

Media_Attachment_Outcome :: struct {
	tag:  enum i32 {
		ACCEPTED,
		REJECTED,
	},
	body: struct #raw_union {
		accepted: struct {
			attachment_index: u32,
			reference:        Media_Attachment_Reference,
		},
		rejected: struct {
			attachment_index: u32,
			rejection:        struct {
				kind:   Media_Rejection_Kind,
				detail: cstring,
			},
		},
	},
}

// Borrowed inputs to upload_media.
Media_Upload_Attachment_Request :: struct {
	file_name:     cstring,
	media_type:    cstring,
	plaintext:     [^]u8,
	plaintext_len: uint,
	dim:           cstring, // nullable
	thumbhash:     cstring, // nullable
}

Media_Upload_Request :: struct {
	attachments:      [^]Media_Upload_Attachment_Request,
	attachments_len:  uint,
	caption:          cstring, // nullable
	send:             bool,
	blossom_server:   cstring, // nullable
	message_tags:     [^]Message_Tag,
	message_tags_len: uint,
}

Media_Upload_Attachment_Result :: struct {
	reference:            Media_Attachment_Reference,
	encrypted_size_bytes: u64,
}

Media_Upload_Result :: struct {
	attachments:     [^]Media_Upload_Attachment_Result,
	attachments_len: uint,
	sent:            ^Send_Summary,
}

Attachment_Kind :: enum i32 {
	JPEG,
	PNG,
	GIF,
	WEBP,
	HEIC,
	AVIF,
	MP4,
	M4A,
	MP3,
	OGG,
	WAVE,
	PDF,
	PLAIN_TEXT,
	ZIP,
	APK,
	EXECUTABLE,
	UNKNOWN,
}

Attachment_Declared_Match :: enum i32 {
	MATCHES,
	DIFFERS,
	UNRECOGNIZED,
}

Attachment_Open_Class :: enum i32 {
	MEDIA,
	DOCUMENT,
	ARCHIVE,
	RUNS_CODE,
}

Attachment_Verification :: struct {
	kind:                Attachment_Kind,
	declared_media_type: cstring,
	declared_match:      Attachment_Declared_Match,
	open_class:          Attachment_Open_Class,
	file_name:           cstring,
}

Attachment_Local_Target :: struct {
	message_id_hex:        cstring,
	source_message_id_hex: cstring,
	attachment_index:      u32,
}

Attachment_Local_Asset :: struct {
	reference:    cstring,
	byte_count:   u64,
	verification: ^Attachment_Verification,
}

Attachment_Local_Asset_List :: struct {
	items: [^]Attachment_Local_Asset,
	len:   uint,
}

Attachment_Handoff :: struct {
	lease:        cstring,
	path:         cstring,
	byte_count:   u64,
	media_type:   cstring,
	file_name:    cstring,
	verification: Attachment_Verification,
}

Media_Download_Result :: struct {
	plaintext:     [^]u8,
	plaintext_len: uint,
	file_name:     cstring,
	media_type:    cstring,
	size_bytes:    u64,
	verification:  Attachment_Verification,
}

// One attachment marmot parsed from a stored event's imeta, any kind.
Media_Record :: struct {
	message_id_hex:   cstring,
	attachment_index: u32,
	direction:        cstring,
	group_id_hex:     cstring,
	sender:           cstring,
	reference:        Media_Attachment_Reference,
	caption:          cstring,
	recorded_at:      u64,
	received_at:      u64,
}

Media_Record_List :: struct {
	items: [^]Media_Record,
	len:   uint,
}

Timeline_Page :: struct {
	messages:        [^]Timeline_Message_Record,
	messages_len:    uint,
	has_more_before: bool,
	has_more_after:  bool,
}

// Layout guards: sizes taken from sizeof() under gcc against the
// vendored marmot.h (x86_64). A mismatch means a mirror drifted from
// the C layout; fix the struct, then update the constant.
#assert(size_of(Timeline_Message_Record) == 376)
#assert(offset_of(Timeline_Message_Record, poll) == 16)
#assert(offset_of(Timeline_Message_Record, group_system) == 240)
#assert(offset_of(Timeline_Message_Record, agent_item) == 248)
#assert(offset_of(Timeline_Message_Record, agent_item_first_event_missing) == 256)
#assert(offset_of(Timeline_Message_Record, thread) == 360)
#assert(offset_of(Timeline_Message_Record, body_quote_preview) == 368)
#assert(size_of(Agent_Item) == 112)
#assert(offset_of(Agent_Item, fields_json) == 56)
#assert(size_of(Poll_Type) == 4)
#assert(size_of(Poll_Option_Result) == 24)
#assert(size_of(Poll_Projection) == 88)
#assert(offset_of(Poll_Projection, poll_type) == 24)
#assert(offset_of(Poll_Projection, participants) == 32)
#assert(offset_of(Poll_Projection, local_selection) == 40)
#assert(offset_of(Poll_Projection, ends_at) == 72)
#assert(offset_of(Poll_Projection, open) == 80)
#assert(size_of(Group_System_Event) == 104)
#assert(size_of(Timeline_Page) == 24)
#assert(size_of(Timeline_Message_Query) == 128)
#assert(size_of(Timeline_Attachment_Type) == 4)
#assert(offset_of(Timeline_Message_Query, sender) == 72)
#assert(offset_of(Timeline_Message_Query, has_since) == 80)
#assert(offset_of(Timeline_Message_Query, since) == 88)
#assert(offset_of(Timeline_Message_Query, has_until) == 96)
#assert(offset_of(Timeline_Message_Query, until) == 104)
#assert(offset_of(Timeline_Message_Query, attachment_type) == 112)
#assert(offset_of(Timeline_Message_Query, search_wall_clock) == 116)
#assert(offset_of(Timeline_Message_Query, cursor_group_id) == 120)
#assert(size_of(Send_Summary) == 32)
#assert(size_of(Member_Resolution_Outcome) == 16)
#assert(size_of(Group_Creation_Result) == 24)
#assert(size_of(Invite_Members_Result) == 24)
#assert(size_of(Chat_List_Row) == 216)
#assert(size_of(Markdown_Document) == 40)
#assert(size_of(Markdown_Block) == 56)
#assert(size_of(Markdown_Inline) == 56)
#assert(offset_of(Markdown_Link_Body, verdict) == 40)
#assert(size_of(Markdown_Link_Verdict) == 40)
#assert(offset_of(Markdown_Link_Verdict, body) == 8)
#assert(size_of(Markdown_List_Item) == 40)
#assert(size_of(Markdown_List_Kind) == 24)
#assert(size_of(Media_Attachment_Reference) == 104)
#assert(offset_of(Media_Attachment_Reference, display_name) == 96)
#assert(size_of(Media_Attachment_Outcome) == 120)
#assert(offset_of(Media_Attachment_Outcome, body) == 8)
#assert(size_of(Media_Upload_Request) == 56)
#assert(size_of(Media_Upload_Attachment_Request) == 48)
#assert(size_of(Media_Upload_Result) == 24)
#assert(size_of(Media_Upload_Attachment_Result) == 112)
#assert(size_of(Attachment_Verification) == 32)
#assert(offset_of(Attachment_Verification, declared_media_type) == 8)
#assert(offset_of(Attachment_Verification, open_class) == 20)
#assert(offset_of(Attachment_Verification, file_name) == 24)
#assert(size_of(Attachment_Local_Target) == 24)
#assert(offset_of(Attachment_Local_Target, attachment_index) == 16)
#assert(size_of(Attachment_Local_Asset) == 24)
#assert(offset_of(Attachment_Local_Asset, verification) == 16)
#assert(size_of(Attachment_Local_Asset_List) == 16)
#assert(size_of(Attachment_Handoff) == 72)
#assert(offset_of(Attachment_Handoff, verification) == 40)
#assert(size_of(Media_Download_Result) == 72)
#assert(offset_of(Media_Download_Result, verification) == 40)
#assert(size_of(Media_Record) == 168)
#assert(offset_of(Media_Record, reference) == 40)
#assert(offset_of(Media_Record, caption) == 144)

String_List :: struct {
	items: [^]cstring,
	len:   uint,
}

// KeyPackage prewarm counters for a prospective member set. Asked
// about a single member, a nonzero reused+network_resolved means that
// member has a KeyPackage to be invited with.
Member_Key_Package_Prewarm_Summary :: struct {
	requested_members:        u64,
	unique_members:           u64,
	reused_members:           u64,
	network_resolved_members: u64,
}

// One MLS key package the account owns: `local` = in the local store,
// `relay` = seen published, `source_relays` = where it was seen.
Account_Key_Package :: struct {
	account_ref:         cstring, // nullable: local account label
	account_id_hex:      cstring,
	key_package_id:      cstring,
	key_package_ref_hex: cstring,
	event_id_hex:        cstring,
	published_at:        u64,
	key_package_bytes:   u64,
	source_relays:       [^]cstring,
	source_relays_len:   uint,
	local:               bool,
	relay:               bool,
}

Account_Key_Package_List :: struct {
	items: [^]Account_Key_Package,
	len:   uint,
}

Account_Key_Package_Relay_Event :: struct {
	account_id_hex, key_package_id, key_package_ref_hex, event_id_hex: cstring,
	created_at, key_package_bytes:                                     u64,
	source_relays:                                                     [^]cstring,
	source_relays_len:                                                 uint,
	is_current:                                                        bool,
}

Account_Key_Package_Relay_Event_List :: struct {
	items: [^]Account_Key_Package_Relay_Event,
	len:   uint,
}

Group_Member_Record :: struct {
	member_id_hex: cstring,
	account:       cstring, // nullable: local account label
	local:         bool,
	device_count:  u32,
}

Group_Member_Details :: struct {
	member_id_hex: cstring,
	account:       cstring, // nullable
	local:         bool,
	is_admin:      bool,
	is_self:       bool,
	npub:          cstring,
	display_name:  cstring, // nullable
	device_count:  u32,
}

// Leading fields of the embedded MarmotAppGroupRecord, mirrored far
// enough to read the group's profile (name/description/avatar_url);
// the rest is padded to the record's 280-byte size.
Group_Record_Head :: struct {
	group_id_hex:              cstring,
	protocol_profile:          i32,
	endpoint:                  cstring,
	profile_present:           bool,
	name:                      cstring, // nullable
	description:               cstring, // nullable
	admins:                    [^]cstring,
	admins_len:                uint,
	relays:                    [^]cstring,
	relays_len:                uint,
	nostr_group_id_hex:        cstring,
	avatar_url:                cstring, // nullable; wins over the Blossom image
	_mid:                      [88]u8, // avatar_dim .. encrypted_media
	disappearing_message_secs: u64, // 0 = messages never expire
	_tail:                     [88]u8, // archived .. leave_blocked
}

// Prefix of MarmotGroupDetails. Reached by pointer only; group_details_free owns it.
Group_Details :: struct {
	group:       Group_Record_Head, // embedded MarmotAppGroupRecord
	members:     [^]Group_Member_Details,
	members_len: uint,
	mls_state:   Group_Mls_State_Head,
}

#assert(size_of(Group_Member_Details) == 48)
#assert(offset_of(Group_Record_Head, description) == 40)
#assert(offset_of(Group_Record_Head, avatar_url) == 88)
#assert(offset_of(Group_Record_Head, disappearing_message_secs) == 184)
#assert(size_of(Group_Record_Head) == 280)
#assert(offset_of(Group_Management_State, can_enable_disbanding) == 30)
#assert(offset_of(Group_Management_State, can_disband) == 31)
#assert(offset_of(Group_Management_State, disband_request) == 48)
#assert(offset_of(Group_Details, members) == 280)
#assert(offset_of(Group_Details, members_len) == 288)
#assert(offset_of(Group_Details, mls_state) == 296)

// Prefix of MarmotAppGroupMlsState, also embedded at the end of Group_Details.
Group_Mls_State_Head :: struct {
	group_id_hex:                cstring,
	protocol_profile:            i32,
	lifecycle_state:             Group_Lifecycle_State,
	epoch:                       u64,
	member_count:                u32,
	unrecoverable:               bool,
	required_app_components:     [^]u16,
	required_app_components_len: uint,
	disbanding_enabled:          bool,
	disbanding:                  bool,
	disbanding_blockers:         [^]cstring,
	disbanding_blockers_len:     uint,
	disband_request:             rawptr,
	convergence_parked:          bool,
}

#assert(offset_of(Group_Mls_State_Head, epoch) == 16)
#assert(offset_of(Group_Mls_State_Head, required_app_components) == 32)
#assert(offset_of(Group_Mls_State_Head, required_app_components_len) == 40)
#assert(offset_of(Group_Mls_State_Head, convergence_parked) == 80)

Group_Rejoin_Invitation :: struct {
	welcome_id_hex:           cstring,
	welcomer_account_id_hex: cstring,
	epoch:                    u64,
	local_state_token:        cstring,
}

Group_Recovery_Status :: struct {
	group_id_hex:              cstring,
	automatic_recovery_failed: bool,
	pending_reinvites:         u32,
	failed_reinvites:          u32,
	rejoin_invitations:        [^]Group_Rejoin_Invitation,
	rejoin_invitations_len:    uint,
}

#assert(size_of(Group_Rejoin_Invitation) == 32)
#assert(offset_of(Group_Recovery_Status, rejoin_invitations) == 24)
#assert(offset_of(Group_Recovery_Status, rejoin_invitations_len) == 32)

// One group's outcome from a retention sweep. Deferred statuses
// (unread, clock skew) mean MDK retries on a later sweep.
Retention_Sweep_Status :: enum i32 {
	NO_EXPIRED_MESSAGES,
	PRUNED,
	DEFERRED_CLOCK_SKEW,
	DEFERRED_UNREAD,
	FAILED,
}

Retention_Sweep_Group_Outcome :: struct {
	group_id_hex:                cstring,
	status:                      Retention_Sweep_Status,
	pruned_messages:             u64,
	secrets_deleted:             u64,
	media_ciphertext_sha256:     [^]cstring, // blobs the caller may now delete
	media_ciphertext_sha256_len: uint,
	failure_kind:                cstring, // nullable
}

Retention_Sweep_Report :: struct {
	groups:     [^]Retention_Sweep_Group_Outcome,
	groups_len: uint,
}

#assert(offset_of(Retention_Sweep_Group_Outcome, status) == 8)
#assert(offset_of(Retention_Sweep_Group_Outcome, failure_kind) == 48)
#assert(size_of(Retention_Sweep_Group_Outcome) == 56)
#assert(size_of(Retention_Sweep_Report) == 16)

Group_Member_Record_List :: struct {
	items: [^]Group_Member_Record,
	len:   uint,
}

Onboarding_Step :: enum u32 {
	Profile, Follows, Relays, Inbox_Relays, Single_Device, Key_Package,
}

Onboarding_Action :: enum i32 {
	Retry, Continue_Without, Use_Recommended_Relays, Edit_Relays, Edit_Profile,
	Edit_Follows, Approve_Repair, Cancel_Repair, Reconnect_Signer, Edit_Discovery_Relays,
	Continue_Anyway, Cancel_Onboarding, Remove_Unusable_Relays,
}

Onboarding_State :: struct {
	step: Onboarding_Step,
	status: enum i32 {Pending, Checking, Passed, Needs_Input, Retryable_Failure, Waiting_For_Signer, Skipped},
	findings: rawptr,
	findings_len: uint,
	actions: [^]Onboarding_Action,
	actions_len: uint,
	has_checked_at: bool,
	checked_at: u64,
}

Onboarding_Proposal :: struct {
	step: Onboarding_Step,
	revision: u64,
	previous_event_id: cstring,
	read_relays: [^]cstring,
	read_relays_len: uint,
	write_relays: [^]cstring,
	write_relays_len: uint,
	profile, follows, relay_repair: rawptr,
	inconclusive: bool,
}

Onboarding_Notice :: struct {
	discovery: enum i32 {None_Found, Other_Installation_Possible, Unknown},
	other_packages: rawptr,
	other_packages_len: uint,
	discovery_complete, has_acknowledged_at: bool,
	acknowledged_at: u64,
}

Onboarding_Snapshot :: struct {
	account_id_hex, recovery_epoch: cstring,
	revision: u64,
	ready: bool,
	steps: [^]Onboarding_State,
	steps_len: uint,
	proposal: ^Onboarding_Proposal,
	single_device_notice: ^Onboarding_Notice,
	cancellation_pending: bool,
	created_inbox_list: rawptr,
}

#assert(size_of(Onboarding_State) == 56)
#assert(size_of(Onboarding_Proposal) == 88)
#assert(size_of(Onboarding_Notice) == 40)
#assert(size_of(Onboarding_Snapshot) == 80)

Account_Summary :: struct {
	label:            cstring,
	account_id_hex:   cstring,
	local_signing:    bool,
	external_signing: bool,
	signed_out:       bool,
	running:          bool,
	unlinked:         bool,
}

Account_Summary_List :: struct {
	items: [^]Account_Summary,
	len:   uint,
}

#assert(size_of(Account_Summary) == 24)
#assert(offset_of(Account_Summary, signed_out) == 18)
#assert(offset_of(Account_Summary, running) == 19)
#assert(offset_of(Account_Summary, unlinked) == 20)

Linked_Device_Status :: enum i32 {
	ACTIVE,
	INACTIVE,
	LEAVING,
	MOVED,
}

Linked_Device :: struct {
	slot_id_hex:                                                              cstring,
	is_this_device:                                                           bool,
	label, client, platform:                                                  cstring,
	linked_at:                                                                u64,
	linked_by_slot_id_hex:                                                    cstring,
	status:                                                                   Linked_Device_Status,
	add_to_all_chats, bring_history, keep_while_inactive, has_last_active_at: bool,
	last_active_at:                                                           u64,
	inactive, removal_pending:                                                bool,
}

Linked_Device_List :: struct {
	items: [^]Linked_Device,
	len:   uint,
}

Closed_Chat_List :: struct {
	items: rawptr, // Only the count is used.
	len:   uint,
}

Chat_History_Import_State :: struct {
	tag:  enum i32 {
		RECEIVING,
		IMPORTED,
	},
	body: struct #raw_union {
		receiving: struct {
			retrying: bool,
		},
		imported:  struct {
			from: History_Import_Source,
			at:   u64,
		},
	},
}

Chat_History_Import :: struct {
	group_id_hex: cstring,
	state:        Chat_History_Import_State,
}

Chat_History_Import_List :: struct {
	items: [^]Chat_History_Import,
	len:   uint,
}

Unrecognized_Sign_In_State :: enum i32 {
	PROMPT,
	NOT_NOW,
	LINKED_ELSEWHERE,
	REJECTED_ELSEWHERE,
}
Sign_In_Response :: enum u32 {
	NOT_NOW,
	REJECT,
	DISMISS,
}

Unrecognized_Sign_In :: struct {
	slot_id_hex, client:           cstring,
	appeared_at, last_seen_at:     u64,
	before_this_device, signed_in: bool,
	state:                         Unrecognized_Sign_In_State,
	linked_by_slot_id_hex:         cstring,
	previously_linked_here:        bool,
	other_pq_key:                  bool,
}

Unrecognized_Sign_In_List :: struct {
	items: [^]Unrecognized_Sign_In,
	len:   uint,
}

Compromise_Warning_Reason :: enum u32 {
	REJECTED_SIGN_IN,
	FOREIGN_OWN_SLOT_KEY_PACKAGE,
}

Compromise_Warning_Item :: struct {
	reason:                           Compromise_Warning_Reason,
	slot_id_hex, key_package_ref_hex: cstring,
	occurred_at:                      u64,
}

Compromise_Warning_Item_List :: struct {
	items: [^]Compromise_Warning_Item,
	len:   uint,
}

Peer_Pq_Key_Alert_Source :: enum u32 {
	KEY_PACKAGE,
	WELCOME,
	COMMIT,
}

Peer_Pq_Key_Alert :: struct {
	account_id_hex, observed_pq_key_hash_hex, pinned_pq_key_hash_hex, group_id_hex: cstring,
	has_leaf_index:                                                                 bool,
	leaf_index:                                                                     u32,
	source:                                                                         Peer_Pq_Key_Alert_Source,
	first_seen_at:                                                                  u64,
}

Peer_Pq_Key_Alert_List :: struct {
	items: [^]Peer_Pq_Key_Alert,
	len:   uint,
}

#assert(offset_of(Peer_Pq_Key_Alert, leaf_index) == 36)
#assert(offset_of(Peer_Pq_Key_Alert, first_seen_at) == 48)
#assert(size_of(Peer_Pq_Key_Alert) == 56)

Device_Link_Emoji :: struct {
	emoji, description: cstring,
}

Device_Link_End_Reason :: enum i32 {
	CANCELLED,
	CANCELLED_ELSEWHERE,
	CODES_DIFFER,
	VERIFICATION_FAILED,
	TIMED_OUT,
	ANSWERED_ELSEWHERE,
	CANNOT_LINK,
	REJECTED,
	LINK_FAILED,
	UPDATE_OTHER_DEVICE,
}

Device_Link_Code :: struct {
	code:     [^]Device_Link_Emoji,
	code_len: uint,
}

New_Device_Link_State :: struct {
	tag:  enum i32 {
		WAITING_FOR_ANSWER,
		COMPARING,
		WAITING_FOR_OTHER_DEVICE,
		JOINING,
		LINKED,
		ENDED,
	},
	body: struct #raw_union {
		comparing: Device_Link_Code,
		ended:     struct {
			reason: Device_Link_End_Reason,
		},
	},
}

Device_Link_Prompt_State :: struct {
	tag:  enum i32 {
		PREPARING,
		COMPARING,
		COMPETING_REQUESTS,
		RATE_LIMITED,
		CANNOT_LINK,
		TOO_MANY_DEVICES,
		LINKING,
		LINKED,
		ADDED_ELSEWHERE,
		ENDED,
		UPDATE_NEW_DEVICE,
		UPDATE_THIS_DEVICE,
	},
	body: struct #raw_union {
		comparing:       Device_Link_Code,
		rate_limited:    struct {
			retry_at: u64,
		},
		cannot_link:     struct {
			missing:     [^]cstring,
			missing_len: uint,
		},
		added_elsewhere: struct {
			device_label, added_by_label: cstring,
		},
		ended:           struct {
			reason: Device_Link_End_Reason,
		},
	},
}

Device_Link_Prompt :: struct {
	prompt_id, slot_id_hex: cstring,
	requested_at:           u64,
	state:                  Device_Link_Prompt_State,
}

Device_Group_Move_State :: enum i32 {
	WAITING_FOR_WELCOME,
	JOINING,
	MADE,
	FAILED,
}

Device_Group_Move_Sibling :: struct {
	slot_id_hex, label:  cstring,
	question_suppressed: bool,
}

Device_Group_Move_View :: struct {
	move_id:                        cstring,
	state:                          Device_Group_Move_State,
	old_siblings:                   [^]Device_Group_Move_Sibling,
	old_siblings_len:               uint,
	overridden_rejection_slots:     [^]cstring,
	overridden_rejection_slots_len: uint,
}

// Prefix of the Marmot-owned snapshot; the app does not read its trailing counters.
Device_Link_Snapshot :: struct {
	new_device:           ^New_Device_Link_State,
	prompts:              [^]Device_Link_Prompt,
	prompts_len:          uint,
	moves:                [^]Device_Group_Move_View,
	moves_len:            uint,
	device_group_stalled: bool,
}

Account_Devices_Activation :: enum i32 {
	ELIGIBLE,
	NOT_ADMIN,
	ALREADY_ENABLED,
	LEGACY_GROUP,
	MEMBERS_NEED_UPDATE,
	DEVICES_NEED_REPLACEMENT,
	DEVICE_LIMIT_EXCEEDED,
}

Account_Devices_Block :: enum i32 {
	NEEDS_UPDATE,
	NEEDS_REPLACEMENT,
	DEVICE_LIMIT_EXCEEDED,
}

Account_Devices_Blocker :: struct {
	account_id_hex: cstring,
	block:          Account_Devices_Block,
}

Account_Devices_Readiness :: struct {
	activation:            Account_Devices_Activation,
	has_own_account:       bool,
	own_account:           Account_Devices_Block,
	blocking_accounts:     [^]Account_Devices_Blocker,
	blocking_accounts_len: uint,
}

#assert(size_of(Account_Devices_Blocker) == 16)
#assert(offset_of(Account_Devices_Readiness, blocking_accounts) == 16)
#assert(size_of(Account_Devices_Readiness) == 32)
#assert(offset_of(Closed_Chat_List, len) == 8)

Group_Change_Not_Delivered :: struct {
	group_id_hex, commit_id_hex, queued_intent_id_hex, intent_kind, reason: cstring,
	at:                                                                     u64,
}

Group_Change_Not_Delivered_List :: struct {
	items: [^]Group_Change_Not_Delivered,
	len:   uint,
}

#assert(size_of(Linked_Device) == 80)
#assert(size_of(Device_Link_Emoji) == 16)
#assert(size_of(New_Device_Link_State) == 24)
#assert(offset_of(New_Device_Link_State, body) == 8)
#assert(size_of(Device_Link_Prompt_State) == 24)
#assert(offset_of(Device_Link_Prompt_State, body) == 8)
#assert(size_of(Device_Link_Prompt) == 48)
#assert(size_of(Device_Group_Move_View) == 48)
#assert(size_of(Device_Group_Move_Sibling) == 24)
#assert(offset_of(Device_Link_Snapshot, new_device) == 0)
#assert(offset_of(Device_Link_Snapshot, prompts) == 8)
#assert(offset_of(Device_Link_Snapshot, prompts_len) == 16)
#assert(offset_of(Device_Link_Snapshot, moves) == 24)
#assert(offset_of(Device_Link_Snapshot, moves_len) == 32)
#assert(offset_of(Device_Link_Snapshot, device_group_stalled) == 40)
#assert(size_of(Unrecognized_Sign_In) == 56)
#assert(size_of(Compromise_Warning_Item) == 32)
#assert(size_of(Chat_History_Import_State) == 32)
#assert(offset_of(Chat_History_Import_State, body) == 8)
#assert(size_of(Chat_History_Import) == 40)
#assert(size_of(Group_Change_Not_Delivered) == 48)

// ── Observability: relay telemetry + audit logs ──────────────────────

// OTLP route for the telemetry exporter. Borrowed input.
Relay_Telemetry_Resource :: struct {
	service_version:         cstring,
	service_instance_id:     cstring,
	deployment_environment:  cstring,
	tenant:                  cstring,
	os_type:                 cstring,
	os_version:              cstring,
	device_model_identifier: cstring,
}

Relay_Telemetry_Runtime_Config :: struct {
	otlp_endpoint:              cstring,
	authorization_bearer_token: cstring,
	resource:                   ^Relay_Telemetry_Resource,
}

Audit_Log_Settings :: struct {
	enabled: bool,
}

#assert(size_of(Audit_Log_Settings) == 1)

Audit_Log_File :: struct {
	account_ref:        cstring,
	path:               cstring,
	file_name:          cstring,
	size_bytes:         u64,
	has_modified_at_ms: bool,
	modified_at_ms:     u64,
}

Audit_Log_File_List :: struct {
	items: [^]Audit_Log_File,
	len:   uint,
}

// still_recording: the deleted file was live and the recorder rotated
// into a fresh one, rather than the file simply being removed.
Audit_Log_Delete_Result :: struct {
	still_recording: bool,
}

// System-sourced provenance stamped on audit files recorded after it is set.
Audit_Log_Source :: struct {
	hardware_model: cstring,
	platform:       cstring,
	app_version:    cstring,
}

// v5 OTLP audit delivery. The cursor is bound to `destination`, so it must
// stay stable across endpoint or token rotation. The returned copy omits
// the token.
Audit_Otlp_Config_V5 :: struct {
	enabled:                    bool,
	destination:                cstring,
	endpoint:                   cstring,
	authorization_bearer_token: cstring,
	allow_loopback_dev:         bool,
}
#assert(size_of(Audit_Otlp_Config_V5) == 40)

@(default_calling_convention = "c", link_prefix = "marmot_")
foreign lib {
	deployment_white_noise :: proc(out: ^^Deployment) -> Status ---
	deployment_free :: proc(deployment: ^Deployment) ---
	deployment_set_discovery_indexer_relays :: proc(deployment: ^Deployment, relays: [^]cstring, relays_len: uint) -> Status ---
	client_new_with_configuration :: proc(root_path: cstring, relay_urls: [^]cstring, relay_urls_len: uint, options: ^Client_Options, deployment: ^Deployment, out_client: ^^Client) -> Status ---
	client_new :: proc(root_path: cstring, relay_urls: [^]cstring, relay_urls_len: uint, deployment: ^Deployment, out_client: ^^Client) -> Status ---
	client_start :: proc(client: ^Client) -> Status ---
	client_shutdown :: proc(client: ^Client) -> Status ---
	client_free :: proc(client: ^Client) ---
	// Called on the caller's thread at the start of every call that takes
	// a client; nil removes it. See strict_ui_begin.
	set_client_call_observer :: proc(observer: proc "c" ()) ---
	nip46_new :: proc(client: ^Client, config_json: cstring, out: ^^Nip46_Session) -> Status ---
	// Every session needs its permission grants reviewed, then approved
	// with the exact reviewed list, before pairing or connecting.
	nip46_review_grants :: proc(session: ^Nip46_Session, out_json: ^cstring) -> Status ---
	nip46_approve_grants :: proc(session: ^Nip46_Session, version: u32, grants: [^]cstring, grants_len: uint) -> Status ---
	// Blocks until the signer relays listen, then yields the nostrconnect URI.
	nip46_pairing_offer :: proc(session: ^Nip46_Session, out_uri: ^cstring) -> Status ---
	nip46_connect :: proc(session: ^Nip46_Session, out_user_hex: ^cstring) -> Status ---
	nip46_export :: proc(session: ^Nip46_Session, out_json: ^cstring) -> Status ---
	// selected_relays_only: nonzero keeps the account off public indexers.
	nip46_login :: proc(client: ^Client, session: ^Nip46_Session, default_relays: [^]cstring, default_len: uint, bootstrap_relays: [^]cstring, bootstrap_len: uint, inbox_relays: [^]cstring, inbox_len: uint, selected_relays_only: u8, out: ^^Account_Summary) -> Status ---
	nip46_register :: proc(client: ^Client, account_ref: cstring, session: ^Nip46_Session) -> Status ---
	// MDK persists login/register credentials and restores them during
	// client_start; resume returns a handle to that restored session.
	nip46_resume :: proc(client: ^Client, account_ref: cstring, out: ^^Nip46_Session) -> Status ---
	// Detaches the account-scoped NIP-46 session and erases its MDK-owned
	// credentials so a replacement session can bind to the same account.
	nip46_remove :: proc(client: ^Client, account_ref: cstring) -> Status ---
	nip46_state :: proc(session: ^Nip46_Session, out_json: ^cstring) -> Status ---
	nip46_cancel :: proc(session: ^Nip46_Session) ---
	nip46_logout :: proc(session: ^Nip46_Session) -> Status ---
	nip46_free :: proc(session: ^Nip46_Session) ---
	// Local signer accounts keep their key in a signer daemon on this
	// machine. probe reads its handshake only (2 s at most, never prompts).
	local_signer_probe :: proc(socket_path: cstring, out_name: ^cstring) -> Status ---
	// Blocks until the signer's prompt is answered; cancel_all ends it.
	local_signer_public_key :: proc(config: ^Local_Signer_Config, out: ^^Local_Signer_Identity) -> Status ---
	local_signer_identity_free :: proc(value: ^Local_Signer_Identity) ---
	local_signer_login :: proc(client: ^Client, config: ^Local_Signer_Config, public_key: cstring, default_relays: [^]cstring, default_len: uint, bootstrap_relays: [^]cstring, bootstrap_len: uint, inbox_relays: [^]cstring, inbox_len: uint, out: ^^Account_Summary) -> Status ---
	// Attaches the signer after a restart, without contacting it.
	local_signer_register :: proc(client: ^Client, config: ^Local_Signer_Config, public_key: cstring) -> Status ---
	// Logs this client out of an account at the signer. Never prompts;
	// gives up after 2 s.
	local_signer_disconnect :: proc(config: ^Local_Signer_Config, public_key: cstring) -> Status ---
	// Ends every local signer request in flight in this process.
	local_signer_cancel_all :: proc() ---

	// Thread-local detail for the most recent failure; free with string_free.
	last_error_message :: proc() -> cstring ---
	string_free :: proc(s: cstring) ---

	list_accounts :: proc(client: ^Client, out: ^^Account_Summary_List) -> Status ---
	account_summary_free :: proc(ptr: ^Account_Summary) ---
	account_summary_list_free :: proc(list: ^Account_Summary_List) ---

	sign_in_account :: proc(client: ^Client, account_ref: cstring, out: ^^Account_Summary) -> Status ---
	sign_out :: proc(client: ^Client, account_ref: cstring, delete_key_packages: u8, out: ^^Sign_Out_Outcome) -> Status ---
	sign_out_outcome_free :: proc(ptr: ^Sign_Out_Outcome) ---
	sign_out_and_wipe :: proc(client: ^Client, account_ref: cstring, out: ^^Wipe_Outcome) -> Status ---
	wipe_outcome_free :: proc(ptr: ^Wipe_Outcome) ---
	remove_account :: proc(client: ^Client, account_ref: cstring) -> Status ---

	device_link_snapshot :: proc(client: ^Client, account_ref: cstring, out: ^^Device_Link_Snapshot) -> Status ---
	start_device_link :: proc(client: ^Client, account_ref: cstring, out: ^^Device_Link_Snapshot) -> Status ---
	reset_device_group_for_repair :: proc(client: ^Client, account_ref: cstring, out: ^^Device_Link_Snapshot) -> Status ---
	confirm_device_link_match :: proc(client: ^Client, account_ref: cstring, out: ^^Device_Link_Snapshot) -> Status ---
	cancel_device_link :: proc(client: ^Client, account_ref: cstring, out: ^^Device_Link_Snapshot) -> Status ---
	dismiss_device_group_move_sibling :: proc(client: ^Client, account_ref, move_id, slot_id_hex: cstring, out: ^^Device_Link_Snapshot) -> Status ---
	link_device :: proc(client: ^Client, account_ref, prompt_id, label: cstring, add_to_all_chats, bring_history: u8, out: ^^Device_Link_Snapshot) -> Status ---
	decline_device_link :: proc(client: ^Client, account_ref, prompt_id: cstring, out: ^^Device_Link_Snapshot) -> Status ---
	device_link_snapshot_free :: proc(ptr: ^Device_Link_Snapshot) ---

	linked_devices :: proc(client: ^Client, account_ref: cstring, out: ^^Linked_Device_List) -> Status ---
	linked_device_list_free :: proc(list: ^Linked_Device_List) ---
	rename_linked_device :: proc(client: ^Client, account_ref, slot_id_hex, label: cstring) -> Status ---
	update_linked_device_settings :: proc(client: ^Client, account_ref, slot_id_hex: cstring, has_add_to_all_chats, add_to_all_chats, has_bring_history, bring_history, has_keep_while_inactive, keep_while_inactive: u8) -> Status ---
	remove_linked_device :: proc(client: ^Client, account_ref, slot_id_hex: cstring) -> Status ---
	removed_device_leftover_chats :: proc(client: ^Client, account_ref: cstring, out: ^u32) -> Status ---
	chats_closed_to_linked_devices :: proc(client: ^Client, account_ref: cstring, out: ^^Closed_Chat_List) -> Status ---
	chat_closed_to_linked_devices_list_free :: proc(list: ^Closed_Chat_List) ---
	rotate_key_package :: proc(client: ^Client, account_ref: cstring, out: ^u64) -> Status ---
	key_package_refresh_overdue :: proc(client: ^Client, account_ref: cstring, out: ^bool) -> Status ---
	unrecognized_sign_ins :: proc(client: ^Client, account_ref: cstring, out: ^^Unrecognized_Sign_In_List) -> Status ---
	check_sign_ins :: proc(client: ^Client, account_ref: cstring, out: ^^Unrecognized_Sign_In_List) -> Status ---
	unrecognized_sign_in_list_free :: proc(list: ^Unrecognized_Sign_In_List) ---
	answer_sign_in :: proc(client: ^Client, account_ref, slot_id_hex: cstring, response: Sign_In_Response) -> Status ---
	start_fresh :: proc(client: ^Client, account_ref: cstring) -> Status ---
	started_fresh :: proc(client: ^Client, account_ref: cstring, out: ^bool) -> Status ---
	compromise_warning :: proc(client: ^Client, account_ref: cstring, out: ^^Compromise_Warning_Item_List) -> Status ---
	compromise_warning_item_list_free :: proc(list: ^Compromise_Warning_Item_List) ---
	dismiss_compromise_warning :: proc(client: ^Client, account_ref: cstring) -> Status ---
	peer_pq_key_alerts :: proc(client: ^Client, account_ref: cstring, out: ^^Peer_Pq_Key_Alert_List) -> Status ---
	confirm_peer_pq_key :: proc(client: ^Client, account_ref, peer_account_id_hex, observed_pq_key_hash_hex: cstring) -> Status ---
	peer_pq_key_alert_list_free :: proc(list: ^Peer_Pq_Key_Alert_List) ---
	chat_history_imports :: proc(client: ^Client, account_ref: cstring, out: ^^Chat_History_Import_List) -> Status ---
	chat_history_import_list_free :: proc(list: ^Chat_History_Import_List) ---

	account_devices_activation :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^^Account_Devices_Readiness) -> Status ---
	account_devices_readiness_free :: proc(ptr: ^Account_Devices_Readiness) ---
	enable_group_disbanding :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^^Group_Mutation_Result) -> Status ---
	disband_group :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^^Disband_Request) -> Status ---
	disband_request_free :: proc(ptr: ^Disband_Request) ---
	acknowledge_disband_failure :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^bool) -> Status ---
	enable_account_devices :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^^Group_Mutation_Result) -> Status ---
	group_mutation_result_free :: proc(ptr: ^Group_Mutation_Result) ---
	acknowledge_group_commit_undelivered :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^bool) -> Status ---
	group_changes_not_delivered :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^^Group_Change_Not_Delivered_List) -> Status ---
	group_change_not_delivered_list_free :: proc(list: ^Group_Change_Not_Delivered_List) ---

	set_account_nip65_relays :: proc(client: ^Client, account_ref: cstring, relays: [^]cstring, relays_len: uint, bootstrap_relays: [^]cstring, bootstrap_relays_len: uint, out: ^^Account_Relay_Lists) -> Status ---
	set_account_inbox_relays :: proc(client: ^Client, account_ref: cstring, relays: [^]cstring, relays_len: uint, bootstrap_relays: [^]cstring, bootstrap_relays_len: uint, out: ^^Account_Relay_Lists) -> Status ---
	publish_relay_lists :: proc(client: ^Client, account_ref: cstring, default_relays: [^]cstring, default_relays_len: uint, bootstrap_relays: [^]cstring, bootstrap_relays_len: uint, inbox_relays: [^]cstring, inbox_relays_len: uint) -> Status ---
	account_relay_lists_free :: proc(ptr: ^Account_Relay_Lists) ---

	classify_relay_endpoints :: proc(client: ^Client, endpoints: [^]cstring, endpoints_len: uint, out: ^^Relay_Endpoint_Classification_List) -> Status ---
	relay_endpoint_classification_list_free :: proc(list: ^Relay_Endpoint_Classification_List) ---

	relay_health :: proc(client: ^Client, out: ^^Relay_Health) -> Status ---
	relay_health_free :: proc(ptr: ^Relay_Health) ---

	// Observability. The *_settings pairs gate whether anything is
	// recorded or sent; the *_config calls only say where it would go.
	set_relay_telemetry_runtime_config :: proc(client: ^Client, config: ^Relay_Telemetry_Runtime_Config) -> Status ---
	telemetry_install_id :: proc(client: ^Client, out: ^cstring) -> Status ---

	audit_log_settings :: proc(client: ^Client, out: ^^Audit_Log_Settings) -> Status ---
	set_audit_log_settings :: proc(client: ^Client, settings: ^Audit_Log_Settings, out: ^^Audit_Log_Settings) -> Status ---
	audit_log_settings_free :: proc(ptr: ^Audit_Log_Settings) ---
	set_audit_log_source :: proc(client: ^Client, source: ^Audit_Log_Source, out: ^^Audit_Log_Source) -> Status ---
	audit_log_source_free :: proc(ptr: ^Audit_Log_Source) ---
	set_audit_otlp_config_v5 :: proc(client: ^Client, config: ^Audit_Otlp_Config_V5, out: ^^Audit_Otlp_Config_V5) -> Status ---
	audit_otlp_config_v5_free :: proc(ptr: ^Audit_Otlp_Config_V5) ---

	audit_log_files :: proc(client: ^Client, out: ^^Audit_Log_File_List) -> Status ---
	audit_log_file_list_free :: proc(list: ^Audit_Log_File_List) ---
	delete_audit_log_file :: proc(client: ^Client, path: cstring, out: ^^Audit_Log_Delete_Result) -> Status ---
	audit_log_delete_result_free :: proc(ptr: ^Audit_Log_Delete_Result) ---

	publish_user_profile :: proc(client: ^Client, account_ref: cstring, profile: ^User_Profile_Metadata, default_relays: [^]cstring, default_relays_len: uint, bootstrap_relays: [^]cstring, bootstrap_relays_len: uint, out: ^^User_Profile_Metadata) -> Status ---
	user_profile_metadata_free :: proc(ptr: ^User_Profile_Metadata) ---

	// NIP-02 follow list. follow/unfollow publish the updated list and
	// write the new follow set.
	account_follows :: proc(client: ^Client, account_ref: cstring, out: ^^String_List) -> Status ---
	follow_user :: proc(client: ^Client, account_ref: cstring, user_ref: cstring, out: ^^String_List) -> Status ---
	unfollow_user :: proc(client: ^Client, account_ref: cstring, user_ref: cstring, out: ^^String_List) -> Status ---

	// Resolve and cache KeyPackages for prospective members. Asked
	// about one member, the counters answer whether that member has a
	// KeyPackage anyone could invite them with.
	prewarm_group_member_key_packages :: proc(client: ^Client, account_ref: cstring, member_refs: [^]cstring, member_refs_len: uint, out: ^^Member_Key_Package_Prewarm_Summary) -> Status ---
	member_key_package_prewarm_summary_free :: proc(ptr: ^Member_Key_Package_Prewarm_Summary) ---

	// Cached kind-0 profile for an account id; out may be NULL with OK.
	user_profile :: proc(client: ^Client, account_id_hex: cstring, out: ^^User_Profile_Metadata) -> Status ---

	// Repopulate that cache for one account id from `relays`. Blocks
	// on the relay round trip.
	refresh_profile :: proc(client: ^Client, account_id_hex: cstring, relays: [^]cstring, relays_len: uint) -> Status ---

	// Any account's published relay lists, keyed by account id rather
	// than a local account: the cached read never touches the network,
	// the refresh fetches from `relays` and updates the cache. An
	// account that has published nothing reports both kinds in
	// `missing` rather than failing. Free with account_relay_lists_free.
	user_relay_lists :: proc(client: ^Client, account_id_hex: cstring, out: ^^Account_Relay_Lists) -> Status ---
	refresh_user_relay_lists :: proc(client: ^Client, account_id_hex: cstring, relays: [^]cstring, relays_len: uint, out: ^^Account_Relay_Lists) -> Status ---

	// Directory/profile lookups; out strings may be NULL with OK.
	npub :: proc(client: ^Client, account_id_hex: cstring, out: ^cstring) -> Status ---
	// Hex id for an npub/hex reference; out may be NULL with OK when the
	// input does not decode.
	account_id_hex :: proc(client: ^Client, reference: cstring, out: ^cstring) -> Status ---
	display_name :: proc(client: ^Client, account_id_hex: cstring, out: ^cstring) -> Status ---
	// Stream directory hits from radius_start to radius_end (at most 2)
	// hops out. timeout_ms 0 waits forever; TIMEOUT and CLOSED leave out
	// NULL. Freeing the subscription cancels the traversal.
	search_users :: proc(client: ^Client, account_id_hex, query: cstring, radius_start, radius_end: u8, out_sub: ^^User_Search_Subscription) -> Status ---
	@(link_name = "marmot_user_search_subscription_next")
	user_search_next :: proc(sub: ^User_Search_Subscription, timeout_ms: u32, out: ^^User_Search_Update) -> Status ---
	@(link_name = "marmot_user_search_subscription_free")
	user_search_free :: proc(sub: ^User_Search_Subscription) ---
	user_search_update_free :: proc(update: ^User_Search_Update) ---
	reveal_nsec :: proc(client: ^Client, account_ref: cstring, out: ^cstring) -> Status ---

	// SENSITIVE: reveal_nsec marks the account key handled-insecurely;
	// the encrypted export seals under `passphrase` (NIP-49) instead.
	export_encrypted_secret_key :: proc(client: ^Client, account_ref: cstring, passphrase: cstring, out: ^cstring) -> Status ---

	// Key-package state and publishing. `out` takes the accepting-relay
	// count; republish reuses the cached package, publish_new mints one.
	account_key_packages :: proc(client: ^Client, account_ref: cstring, bootstrap_relays: [^]cstring, bootstrap_relays_len: uint, out: ^^Account_Key_Package_List) -> Status ---
	account_key_package_list_free :: proc(list: ^Account_Key_Package_List) ---
	account_key_package_relay_events :: proc(client: ^Client, account_ref: cstring, bootstrap_relays: [^]cstring, bootstrap_relays_len: uint, out: ^^Account_Key_Package_Relay_Event_List) -> Status ---
	account_key_package_relay_event_list_free :: proc(list: ^Account_Key_Package_Relay_Event_List) ---
	verify_public_nostr_event_json :: proc(event_json: cstring, out: ^u8) -> Status ---
	delete_account_key_package :: proc(client: ^Client, account_ref, event_id_hex: cstring, relays: [^]cstring, relays_len: uint, out: ^u64) -> Status ---
	publish_new_key_package :: proc(client: ^Client, account_ref: cstring, out: ^u64) -> Status ---
	republish_key_package :: proc(client: ^Client, account_ref: cstring, out: ^u64) -> Status ---

	account_nip65_relays :: proc(client: ^Client, account_ref: cstring, out: ^^String_List) -> Status ---
	account_inbox_relays :: proc(client: ^Client, account_ref: cstring, out: ^^String_List) -> Status ---
	string_list_free :: proc(list: ^String_List) ---

	group_members :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, out: ^^Group_Member_Record_List) -> Status ---
	group_details :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, out: ^^Group_Details) -> Status ---
	group_details_free :: proc(ptr: ^Group_Details) ---
	group_mls_state :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, out: ^^Group_Mls_State_Head) -> Status ---
	app_group_mls_state_free :: proc(ptr: ^Group_Mls_State_Head) ---
	retry_group_convergence :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, out: ^^Send_Summary) -> Status ---
	group_recovery_status :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^^Group_Recovery_Status) -> Status ---
	group_recovery_status_free :: proc(ptr: ^Group_Recovery_Status) ---
	confirm_group_rejoin :: proc(client: ^Client, account_ref, welcome_id_hex, local_state_token: cstring, out: ^^Group_Recovery_Status) -> Status ---
	decline_group_rejoin :: proc(client: ^Client, account_ref, welcome_id_hex: cstring) -> Status ---

	invite_members :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, member_refs: [^]cstring, member_refs_len: uint, out: ^^Invite_Members_Result) -> Status ---
	invite_members_free :: proc(ptr: ^Invite_Members_Result) ---
	remove_members :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, member_refs: [^]cstring, member_refs_len: uint, out: ^^Send_Summary) -> Status ---
	promote_admin :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, member_ref: cstring, out: ^^Send_Summary) -> Status ---
	demote_admin :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, member_ref: cstring, out: ^^Send_Summary) -> Status ---
	app_group_member_record_list_free :: proc(list: ^Group_Member_Record_List) ---

	// Blocking-next subscription to the account's chat-list projection;
	// timeout_ms 0 waits forever, shutdown yields CLOSED.
	subscribe_chat_list :: proc(client: ^Client, account_ref: cstring, include_archived: bool, out_sub: ^^Chat_List_Subscription) -> Status ---
	chat_list_subscription_next :: proc(sub: ^Chat_List_Subscription, timeout_ms: u32, out: ^^Chat_List_Row) -> Status ---
	chat_list_subscription_free :: proc(sub: ^Chat_List_Subscription) ---

	// Runtime-event firehose (all accounts). Items are opaque wake
	// signals; timeout_ms 0 waits forever, shutdown yields CLOSED.
	subscribe_events :: proc(client: ^Client, out_sub: ^^Events_Subscription) -> Status ---
	events_subscription_next :: proc(sub: ^Events_Subscription, timeout_ms: u32, out: ^^Runtime_Event) -> Status ---
	events_subscription_free :: proc(sub: ^Events_Subscription) ---
	event_free :: proc(event: ^Runtime_Event) ---

	// Reuse leaves the existing DM's timer and roles unchanged.
	start_direct_chat_with_options :: proc(client: ^Client, account_ref, peer_account_id: cstring, options: ^Direct_Conversation_Options, out: ^cstring) -> Status ---
	create_group :: proc(client: ^Client, account_ref: cstring, name: cstring, member_refs: [^]cstring, member_refs_len: uint, description: cstring, out: ^^Group_Creation_Result) -> Status ---
	create_group_with_options :: proc(client: ^Client, account_ref, name: cstring, member_refs: [^]cstring, member_refs_len: uint, options: ^Create_Group_Options, out: ^^Group_Creation_Result) -> Status ---
	group_creation_free :: proc(ptr: ^Group_Creation_Result) ---
	send_text :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, text: cstring, out: ^^Send_Summary) -> Status ---
	// App-defined event: any non-reserved kind with caller-built tags
	// (borrowed, MarmotStringArray rows == Message_Tag layout).
	send_custom_event :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, kind: u64, tags: [^]Message_Tag, tags_len: uint, content: cstring, out: ^^Send_Summary) -> Status ---
	send_tagged_text :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, tags: [^]Message_Tag, tags_len: uint, content: cstring, out: ^^Send_Summary) -> Status ---
	// Kind-9 media from upload_media(send=false) references plus extra
	// tags that name them (NIP-30 emoji). imeta tags are rejected.
	send_tagged_media :: proc(client: ^Client, account_ref, group_id_hex: cstring, attachments: [^]Media_Attachment_Reference, attachments_len: uint, tags: [^]Message_Tag, tags_len: uint, caption: cstring, out: ^^Send_Summary) -> Status ---
	send_thread_message :: proc(client: ^Client, account_ref, group_id_hex, parent_message_id, text: cstring, attachments: [^]Media_Attachment_Reference, attachments_len: uint, tags: [^]Message_Tag, tags_len: uint, out: ^^Send_Summary) -> Status ---
	// OK with a nil out means the parent or its root is unavailable.
	thread_reply_context :: proc(client: ^Client, account_ref, group_id_hex, parent_message_id: cstring, out: ^^Thread_Reply_Context) -> Status ---
	thread_reply_context_free :: proc(out: ^Thread_Reply_Context) ---
	// Sonar stickers. Packs, the kind-10031 installed list and asset
	// downloads all live in MDK; `input` is a coordinate, naddr or pack link.
	sticker_packs :: proc(client: ^Client, account_ref: cstring, installed_only: u8, search: cstring, has_limit: u8, limit: u32, out: ^^Sticker_Pack_List) -> Status ---
	sticker_pack :: proc(client: ^Client, account_ref, input: cstring, out: ^^Sticker_Pack) -> Status ---
	sync_sticker_packs :: proc(client: ^Client, account_ref: cstring, out: ^^Sticker_Sync_Result) -> Status ---
	fetch_sticker_pack :: proc(client: ^Client, account_ref, input: cstring, out: ^^Sticker_Pack) -> Status ---
	install_sticker_pack :: proc(client: ^Client, account_ref, input: cstring, out: ^^Sticker_Pack) -> Status ---
	uninstall_sticker_pack :: proc(client: ^Client, account_ref, input: cstring) -> Status ---
	fetch_sticker_asset :: proc(client: ^Client, account_ref, pack_coordinate, shortcode, plaintext_sha256: cstring, out: ^^Sticker_Asset) -> Status ---
	// Reply and effect rows ride in `tags`; MDK rejects `imeta` and a second `sticker`.
	send_tagged_sticker :: proc(client: ^Client, account_ref, group_id_hex, pack_coordinate, shortcode, plaintext_sha256: cstring, tags: [^]Message_Tag, tags_len: uint, out: ^^Send_Summary) -> Status ---
	sticker_pack_free :: proc(pack: ^Sticker_Pack) ---
	sticker_pack_list_free :: proc(list: ^Sticker_Pack_List) ---
	sticker_asset_free :: proc(asset: ^Sticker_Asset) ---
	sticker_sync_result_free :: proc(result: ^Sticker_Sync_Result) ---
	create_tagged_poll :: proc(client: ^Client, account_ref, group_id_hex: cstring, question: cstring, options: [^]cstring, options_len: uint, poll_type: u32, has_ends_at: u8, ends_at: u64, tags: [^]Message_Tag, tags_len: uint, out: ^^Send_Summary) -> Status ---
	cast_poll_vote :: proc(client: ^Client, account_ref, group_id_hex: cstring, poll_event_id: cstring, option_ids: [^]cstring, option_ids_len: uint, out: ^^Send_Summary) -> Status ---
	react_to_message :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, target_message_id: cstring, emoji: cstring, out: ^^Send_Summary) -> Status ---
	// Kind-7 with uploaded attachments as imeta plus tags naming them
	// (NIP-30 emoji). imeta rows in tags are rejected.
	react_with_media :: proc(client: ^Client, account_ref, group_id_hex, target_message_id, emoji: cstring, attachments: [^]Media_Attachment_Reference, attachments_len: uint, tags: [^]Message_Tag, tags_len: uint, out: ^^Send_Summary) -> Status ---
	unreact_from_message :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, target_message_id: cstring, out: ^^Send_Summary) -> Status ---
	reply_to_message :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, target_message_id: cstring, text: cstring, out: ^^Send_Summary) -> Status ---

	set_group_archived :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, archived: bool, out: ^^App_Group_Record) -> Status ---
	// Timed when has_muted_until_ms is set; otherwise indefinite.
	set_chat_muted :: proc(client: ^Client, account_ref, group_id_hex: cstring, has_muted_until_ms: u8, muted_until_ms: i64, out: ^^Chat_Notification_Settings) -> Status ---
	clear_chat_muted :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^^Chat_Notification_Settings) -> Status ---
	chat_notification_settings_free :: proc(ptr: ^Chat_Notification_Settings) ---
	group_management_state :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^^Group_Management_State) -> Status ---
	group_management_state_free :: proc(ptr: ^Group_Management_State) ---
	leave_group :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, out: ^^Send_Summary) -> Status ---
	delete_group_local :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, out_deleted: ^bool) -> Status ---
	forget_solo_group_local :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, out_forgotten: ^bool) -> Status ---
	accept_group_invite :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, out: ^^App_Group_Record) -> Status ---
	decline_group_invite :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, out: ^^Group_Invite_Decline_Result) -> Status ---
	update_group_profile :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, name: cstring, description: cstring, out: ^^Send_Summary) -> Status ---
	update_message_retention :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, disappearing_message_secs: u64, out: ^^Send_Summary) -> Status ---
	sweep_expired_retention :: proc(client: ^Client, account_ref: cstring, now_ms: u64, out: ^^Retention_Sweep_Report) -> Status ---
	retention_sweep_report_free :: proc(ptr: ^Retention_Sweep_Report) ---
	update_group_avatar_url :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, url: cstring, dim: cstring, thumbhash: cstring, out: ^^Send_Summary) -> Status ---

	// Encrypted-Blossom group avatar: update_group_image encrypts and
	// uploads the raw bytes then commits them (admin only), download
	// fetches and decrypts the committed one. Free the buffer with
	// bytes_free.
	update_group_image :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, plaintext: [^]u8, plaintext_len: uint, media_type: cstring, out: ^^Send_Summary) -> Status ---
	download_group_blossom_image :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, out_data: ^[^]u8, out_len: ^uint) -> Status ---
	bytes_free :: proc(data: [^]u8, len: uint) ---
	mark_timeline_message_read :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, message_id_hex: cstring, out: ^^Chat_List_Row) -> Status ---

	app_group_record_free :: proc(ptr: ^App_Group_Record) ---
	group_invite_decline_result_free :: proc(ptr: ^Group_Invite_Decline_Result) ---
	edit_message :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, target_message_id: cstring, content: cstring, out: ^^Send_Summary) -> Status ---
	delete_message :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, target_message_id: cstring, out: ^^Send_Summary) -> Status ---
	send_summary_free :: proc(ptr: ^Send_Summary) ---

	upload_media :: proc(client: ^Client, account_ref: cstring, group_id_hex: cstring, request: ^Media_Upload_Request, out: ^^Media_Upload_Result) -> Status ---
	upload_profile_image :: proc(client: ^Client, account_ref: cstring, data: [^]u8, data_len: uint, media_type: cstring, blossom_server: cstring, out: ^cstring) -> Status ---
	media_upload_result_free :: proc(ptr: ^Media_Upload_Result) ---
	download_media :: proc(client: ^Client, account_ref, group_id_hex, message_id_hex: cstring, reference: ^Media_Attachment_Reference, out: ^^Media_Download_Result) -> Status ---
	media_download_result_free :: proc(ptr: ^Media_Download_Result) ---
	attachment_local_assets :: proc(client: ^Client, account_ref, group_id_hex: cstring, targets: ^Attachment_Local_Target, targets_len: uint, out: ^^Attachment_Local_Asset_List) -> Status ---
	attachment_local_asset_list_free :: proc(ptr: ^Attachment_Local_Asset_List) ---
	// Every stored imeta attachment in the group; has_limit 0 = all.
	list_media :: proc(client: ^Client, account_ref, group_id_hex: cstring, has_limit: u8, limit: u32, out: ^^Media_Record_List) -> Status ---
	media_record_list_free :: proc(ptr: ^Media_Record_List) ---

	timeline_messages :: proc(client: ^Client, account_ref: cstring, query: ^Timeline_Message_Query, out: ^^Timeline_Page) -> Status ---
	timeline_page_free :: proc(ptr: ^Timeline_Page) ---
	@(link_name = "marmot_subscribe_timeline_messages")
	timeline_subscribe :: proc(client: ^Client, account, group: cstring, has_limit: bool, limit: u32, out: ^^Timeline_Subscription) -> Status ---
	@(link_name = "marmot_timeline_subscription_snapshot")
	timeline_snapshot :: proc(sub: ^Timeline_Subscription, out: ^^Timeline_Page) -> Status ---
	@(link_name = "marmot_timeline_subscription_next")
	timeline_next :: proc(sub: ^Timeline_Subscription, timeout_ms: u32, out: ^^Timeline_Page) -> Status ---
	@(link_name = "marmot_timeline_subscription_paginate_backwards")
	timeline_back :: proc(sub: ^Timeline_Subscription, count: u32, out: ^^Timeline_Page) -> Status ---
	@(link_name = "marmot_timeline_subscription_paginate_forwards")
	timeline_forward :: proc(sub: ^Timeline_Subscription, count: u32, out: ^^Timeline_Page) -> Status ---
	@(link_name = "marmot_timeline_subscription_free")
	timeline_sub_free :: proc(sub: ^Timeline_Subscription) ---

	parse_markdown :: proc(client: ^Client, text: cstring, out: ^^Markdown_Document) -> Status ---
	markdown_document_free :: proc(ptr: ^Markdown_Document) ---

	chat_list_row_free :: proc(ptr: ^Chat_List_Row) ---
	presented_chat_list :: proc(client: ^Client, account_ref: cstring, include_archived: bool, out: ^^Presented_Chat_List) -> Status ---
	presented_chat_list_row :: proc(client: ^Client, account_ref, group_id_hex: cstring, out: ^^Presented_Chat_Row) -> Status ---
	presented_chat_row_free :: proc(row: ^Presented_Chat_Row) ---
	@(link_name = "marmot_presented_chat_list_snapshot_free")
	presented_chat_list_free :: proc(list: ^Presented_Chat_List) ---
	folder_unread_mentions :: proc(client: ^Client, account_ref: cstring, out: ^^String_List) -> Status ---
	folder_pending_sends :: proc(client: ^Client, account_ref: cstring, out: ^^String_List) -> Status ---

	// Empty inbox_relays declares default_relays as the kind-10050 list too.
	create_identity :: proc(client: ^Client, default_relays: [^]cstring, default_relays_len: uint, bootstrap_relays: [^]cstring, bootstrap_relays_len: uint, inbox_relays: [^]cstring, inbox_relays_len: uint, selected_relays_only: u8, out: ^^Account_Summary) -> Status ---
	begin_onboarding :: proc(client: ^Client, nsec: cstring, defaults: [^]cstring, defaults_len: uint, discovery: [^]cstring, discovery_len: uint, inbox: [^]cstring, inbox_len: uint, out: ^^Onboarding_Snapshot) -> Status ---
	onboarding_snapshot :: proc(client: ^Client, account: cstring, out: ^^Onboarding_Snapshot) -> Status ---
	run_onboarding :: proc(client: ^Client, account: cstring, out: ^^Onboarding_Snapshot) -> Status ---
	retry_onboarding_step :: proc(client: ^Client, account: cstring, step: Onboarding_Step, out: ^^Onboarding_Snapshot) -> Status ---
	continue_onboarding_without :: proc(client: ^Client, account: cstring, step: Onboarding_Step, out: ^^Onboarding_Snapshot) -> Status ---
	propose_onboarding_recommended_relays :: proc(client: ^Client, account: cstring, step: Onboarding_Step, out: ^^Onboarding_Snapshot) -> Status ---
	approve_onboarding_repair :: proc(client: ^Client, account: cstring, revision: u64, out: ^^Onboarding_Snapshot) -> Status ---
	approve_onboarding_repair_in_epoch :: proc(client: ^Client, account: cstring, revision: u64, epoch: cstring, out: ^^Onboarding_Snapshot) -> Status ---
	acknowledge_onboarding_single_device :: proc(client: ^Client, account: cstring, revision: u64, out: ^^Onboarding_Snapshot) -> Status ---
	acknowledge_onboarding_single_device_in_epoch :: proc(client: ^Client, account: cstring, revision: u64, epoch: cstring, out: ^^Onboarding_Snapshot) -> Status ---
	cancel_onboarding :: proc(client: ^Client, account: cstring) -> Status ---
	onboarding_snapshot_free :: proc(snapshot: ^Onboarding_Snapshot) ---
	login :: proc(client: ^Client, identity: cstring, default_relays: [^]cstring, default_relays_len: uint, bootstrap_relays: [^]cstring, bootstrap_relays_len: uint, inbox_relays: [^]cstring, inbox_relays_len: uint, selected_relays_only: u8, out: ^^Account_Summary) -> Status ---
}

// Copy the thread-local error detail into an Odin string and release
// the C allocation. Returns "" when there is no detail.
last_error :: proc() -> string {
	msg := last_error_message()
	if msg == nil {
		return ""
	}
	s := string(msg)
	out := make([]u8, len(s))
	copy(out, s)
	string_free(msg)
	return string(out)
}


Duration_Bucket :: struct {
	upper_bound_ms, count: u64,
}
Duration_Histogram :: struct {
	buckets:                [^]Duration_Bucket,
	buckets_len:            uint,
	overflow_count, sum_ms: u64,
}
Performance_Operation :: struct {
	attempts, successes, failures: u64,
	duration_ms:                   Duration_Histogram,
}
Performance_Snapshot :: struct {
	app_start:                                   Performance_Operation,
	directory_subscription_sync:                 Performance_Operation,
	account_reconcile:                           Performance_Operation,
	account_open:                                Performance_Operation,
	account_worker_readiness:                    Performance_Operation,
	account_session_open:                        Performance_Operation,
	account_group_hydration:                     Performance_Operation,
	account_profile_load:                        Performance_Operation,
	account_transport_activation:                Performance_Operation,
	account_subscription_registration:           Performance_Operation,
	account_catch_up:                            Performance_Operation,
	account_sync:                                Performance_Operation,
	account_setup_advisory_step:                 Performance_Operation,
	account_bootstrap_relay_and_follow_publish:  Performance_Operation,
	account_default_profile_publish:             Performance_Operation,
	account_initial_key_package_publish:         Performance_Operation,
	account_initial_sync_overlap:                Performance_Operation,
	account_setup_identity_local:                Performance_Operation,
	account_setup_storage_local:                 Performance_Operation,
	account_setup_profile_local:                 Performance_Operation,
	account_setup_key_package_local:             Performance_Operation,
	account_setup_local_ready_handoff:           Performance_Operation,
	account_setup_network_ready:                 Performance_Operation,
	sqlcipher_migration_probe_runs:              u64,
	sqlcipher_migration_probe_skips:             u64,
	inbound_delivery_projection:                 Performance_Operation,
	outbound_message_send:                       Performance_Operation,
	outbound_message_queue_wait:                 Performance_Operation,
	outbound_message_local_projection:           Performance_Operation,
	outbound_message_local_accept:               Performance_Operation,
	outbound_message_publish:                    Performance_Operation,
	outbound_message_response:                   Performance_Operation,
	host_outbound_message_visible:               Performance_Operation,
	host_inbound_message_visible:                Performance_Operation,
	group_create_queue_wait:                     Performance_Operation,
	group_create_key_package_lookup:             Performance_Operation,
	group_member_key_package_prewarm:            Performance_Operation,
	group_create_key_package_cache_reuse:        Performance_Operation,
	group_create_key_package_network_resolution: Performance_Operation,
	group_create_image_preprocess:               Performance_Operation,
	group_create_image_upload:                   Performance_Operation,
	group_create_mls_prepare_persist:            Performance_Operation,
	group_create_pending_welcome_index:          Performance_Operation,
	group_create_welcome_publish:                Performance_Operation,
	group_create_local_projection_save:          Performance_Operation,
	group_create_response_handoff:               Performance_Operation,
	group_create_subscription_refresh:           Performance_Operation,
	group_create_post_mutation_catch_up:         Performance_Operation,
	group_create_total_caller_latency:           Performance_Operation,
	group_invite_members:                        Performance_Operation,
	group_invite_key_package_lookup:             Performance_Operation,
	group_invite_routing_refresh:                Performance_Operation,
	group_invite_pre_send_sync:                  Performance_Operation,
	group_invite_engine_publish:                 Performance_Operation,
	group_invite_local_refresh:                  Performance_Operation,
	group_invite_notification_trigger:           Performance_Operation,
	group_invite_welcome_publish:                Performance_Operation,
	group_invite_post_mutation_catch_up:         Performance_Operation,
	group_promote_admin:                         Performance_Operation,
	group_details_read:                          Performance_Operation,
	group_conversation_snapshot_read:            Performance_Operation,
	chat_list_row_read:                          Performance_Operation,
	existing_direct_conversation_read:           Performance_Operation,
	group_mls_state_read:                        Performance_Operation,
	group_roster_read:                           Performance_Operation,
	group_accept_invite:                         Performance_Operation,
	media_upload:                                Performance_Operation,
	media_download:                              Performance_Operation,
	media_download_queue_wait:                   Performance_Operation,
	media_download_preparation:                  Performance_Operation,
	media_download_host_setup:                   Performance_Operation,
	media_download_response_headers:             Performance_Operation,
	media_download_first_byte:                   Performance_Operation,
	media_download_body_transfer:                Performance_Operation,
	media_download_locator_failover:             Performance_Operation,
	media_download_ciphertext_verify:            Performance_Operation,
	media_download_decrypt:                      Performance_Operation,
	media_download_plaintext_verify:             Performance_Operation,
	host_splash_ready:                           Performance_Operation,
	host_foreground_local_ready:                 Performance_Operation,
}
Host_Performance :: enum u32 {
	Splash_Ready,
	Foreground_Local_Ready,
	Outbound_Message_Visible,
	Inbound_Message_Visible,
	Conversation_Local_Visible,
	Conversation_Composer_Ready,
	Linux_Startup_Before_Vault,
	Linux_Startup_After_Vault,
	Window_Init,
	Fonts_Init,
	Runtime_Init,
	Account_Load,
	Account_Switch,
	Frame_Update,
	Frame_Layout,
	Frame_Draw,
	Frame_Present,
	Linux_Frame_Post_Present,
	Linux_Frame_Until_Present,
	Linux_Frame_Idle_Wait,
	Chat_List_Load,
	Contacts_Load,
	Archived_Chat_List_Load,
	Profile_Load,
	Profile_Read,
	Timeline_Open,
	Timeline_Page,
	Timeline_Handoff,
	Timeline_Apply,
	Message_Send,
	Message_Search,
	Conversation_Search,
	Media_Queue_Wait,
	Media_Prepare,
	Media_Load,
	Media_Cache_Read,
	Media_Decode,
	Media_Apply,
	Linux_Vault_Derive_Key,
	Linux_Vault_Open,
	Linux_Vault_Create,
	Linux_Vault_Persist,
	Settings_Save,
}
Performance_Outcome :: enum u32 {
	Success,
	Failure,
	Cancelled,
	Timeout,
	Unavailable,
}

foreign lib {
	@(link_name = "marmot_app_performance_snapshot")
	performance_snapshot :: proc(client: ^Client, out: ^^Performance_Snapshot) -> Status ---
	@(link_name = "marmot_app_performance_snapshot_free")
	performance_snapshot_free :: proc(snapshot: ^Performance_Snapshot) ---
	@(private = "file", link_name = "marmot_record_host_performance")
	record_host_performance_c :: proc(client: ^Client, operation: Host_Performance, duration_ms: u64, outcome: Performance_Outcome) -> Status ---
}

// An in-memory counter update, made from the frame loop by design, so
// strict_observe lets it through.
record_host_performance :: proc(
	client: ^Client,
	operation: Host_Performance,
	duration_ms: u64,
	outcome: Performance_Outcome,
) -> Status {
	strict_quiet = true
	defer strict_quiet = false
	return record_host_performance_c(client, operation, duration_ms, outcome)
}

// Combined diagnostics consent supersedes the legacy telemetry setter.
Diagnostics_Decision :: enum u32 {
	Acceptance_Required,
	Declined,
	Granted,
}
Diagnostics_Consent :: enum u8 {
	Decline,
	Grant,
}
Diagnostics_Settings :: struct {
	decision:                           Diagnostics_Decision,
	policy_revision, registry_revision: cstring,
	updated_at_ms:                      i64,
	previously_enabled:                 u8,
}
Diagnostics_Exporter :: enum u32 {
	Disabled,
	Consent_Required,
	Unconfigured,
	Unsupported_Build,
	Ready,
	Configuration_Rejected,
}
Diagnostics_Status :: struct {
	consent:                                                         Diagnostics_Decision,
	telemetry, product_analytics:                                    Diagnostics_Exporter,
	queued_events, dropped_events, accepted_batches, failed_batches: u64,
}
foreign lib {
	@(link_name = "marmot_usage_diagnostics_settings")
	diagnostics_settings :: proc(client: ^Client, out: ^^Diagnostics_Settings) -> Status ---
	@(link_name = "marmot_usage_diagnostics_settings_free")
	diagnostics_settings_free :: proc(settings: ^Diagnostics_Settings) ---
	@(link_name = "marmot_set_usage_diagnostics_consent")
	set_diagnostics_consent :: proc(client: ^Client, consent: Diagnostics_Consent, out: ^^Diagnostics_Settings) -> Status ---
	@(link_name = "marmot_usage_diagnostics_status")
	diagnostics_status :: proc(client: ^Client, out: ^^Diagnostics_Status) -> Status ---
	@(link_name = "marmot_usage_diagnostics_status_free")
	diagnostics_status_free :: proc(status: ^Diagnostics_Status) ---
}

App_Message_Record :: struct {
	message_id_hex, direction, group_id_hex, sender, plaintext: cstring,
	content_tokens:                                             Markdown_Document,
	kind:                                                       u64,
	tags:                                                       [^]Message_Tag,
	tags_len:                                                   uint,
	sticker:                                                    ^Sticker_Ref,
	has_source_epoch:                                           bool,
	source_epoch:                                               u64,
	has_retention_seconds:                                      bool,
	retention_seconds:                                          u64,
	has_retention_expires_at:                                   bool,
	retention_expires_at:                                       u64,
	recorded_at, received_at:                                   u64,
	invalidated:                                                bool,
}
App_Message_List :: struct {
	items: [^]App_Message_Record,
	len:   uint,
}
foreign lib {
	@(link_name = "marmot_messages")
	messages :: proc(client: ^Client, account, group: cstring, has_limit: u8, limit: u32, kinds: [^]u64, kinds_len: uint, out: ^^App_Message_List) -> Status ---
	@(link_name = "marmot_app_message_record_list_free")
	app_message_list_free :: proc(value: ^App_Message_List) ---
}

#assert(size_of(App_Message_Record) == 184)
#assert(offset_of(App_Message_Record, invalidated) == 176)

Timeline_Edit_Summary :: struct {
	edit_count: u64,
	latest_id:  cstring,
	edited_at:  u64,
}
Timeline_Edit_Version :: struct {
	id:        cstring,
	edited_at: u64,
	plaintext: cstring,
}
Timeline_Edit_Page :: struct {
	versions: [^]Timeline_Edit_Version,
	len:      uint,
	has_more: bool,
}
@(default_calling_convention = "c")
foreign lib {
	@(link_name = "marmot_message_edit_history")
	message_edit_history :: proc(client: ^Client, account, group, target: cstring, has_before: u8, before: u64, before_id: cstring, limit: u32, out: ^^Timeline_Edit_Page) -> Status ---
	@(link_name = "marmot_timeline_edit_history_page_free")
	edit_history_free :: proc(page: ^Timeline_Edit_Page) ---
}

// StrictMode for the UI thread. strict_ui_begin binds the client-call
// observer to the calling thread: from then on, each distinct stack that
// reaches the runtime from that thread is printed once, so a call that
// blocks the frame shows up with its caller:
//
//   strict: marmot call on the UI thread
//       #0 marmot.strict_observe ...
//       #2 marmot_presented_chat_list ...
//       #3 main.load_chat_list ...
//
// Calls from other threads only pay a thread-id compare. The runtime
// library outlives an app reload, so strict_ui_end must run before the
// observer's code unloads.
@(private = "file")
strict_thread: int // 0 while unbound
@(private = "file")
strict_allocator: runtime.Allocator
@(private = "file")
strict_seen: map[u64]struct{}
// Set around a call known not to block, on the calling thread only.
@(private = "file", thread_local)
strict_quiet: bool

strict_ui_begin :: proc() {
	strict_allocator = context.allocator
	sync.atomic_store(&strict_thread, sync.current_thread_id())
	set_client_call_observer(strict_observe)
}

strict_ui_end :: proc() {
	set_client_call_observer(nil)
	sync.atomic_store(&strict_thread, 0)
	delete(strict_seen)
	strict_seen = nil
}

@(private = "file")
strict_observe :: proc "c" () {
	if strict_quiet || sync.atomic_load(&strict_thread) != sync.current_thread_id() {return}
	context = runtime.default_context()
	context.allocator = strict_allocator
	bt := trace.capture()
	key := hash.fnv64a(slice.to_bytes(bt.trace[:bt.len]))
	if key in strict_seen {return}
	strict_seen[key] = {}
	fmt.eprintln("strict: marmot call on the UI thread")
	when ODIN_OS == .Darwin {
		// Odin's resolver requires Apple's private CoreSymbolication framework.
		backtrace_symbols_fd(raw_data(bt.trace[:]), i32(bt.len), 2)
	} else {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		lines, err := trace.resolve(bt, context.temp_allocator, context.temp_allocator)
		if err != nil {
			fmt.eprintfln("\tno backtrace: %s", trace.resolve_err_string(err))
			return
		}
		trace.print(lines)
	}
}
