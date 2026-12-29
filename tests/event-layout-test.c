#include <stddef.h>
#include "marmot.h"

/* The Odin binding reads only these prefixes of runtime-owned events. */
_Static_assert(sizeof(MarmotEvent_Tag) == 4, "event tag width");
_Static_assert(MARMOT_EVENT_GROUP_JOINED == 0, "group joined tag");
_Static_assert(MARMOT_EVENT_GROUP_STATE_UPDATED == 1, "group state tag");
_Static_assert(MARMOT_EVENT_MESSAGE_RECEIVED == 2, "message received tag");
_Static_assert(MARMOT_EVENT_PROJECTION_UPDATED == 3, "projection tag");
_Static_assert(MARMOT_EVENT_GROUP_EVENT == 4, "group event tag");
_Static_assert(MARMOT_EVENT_ACCOUNT_ERROR == 5, "account error tag");
_Static_assert(MARMOT_EVENT_WELCOME_DELIVERY_PENDING == 6, "welcome tag");
_Static_assert(MARMOT_EVENT_INVITE_DELIVERY_CHANGED == 7, "invite delivery tag");
_Static_assert(MARMOT_EVENT_EPOCH_STALL_ESCALATED == 8, "stall tag");
_Static_assert(MARMOT_EVENT_GROUP_CHANGE_SUPERSEDED == 9, "superseded tag");
_Static_assert(MARMOT_EVENT_HISTORY_NOTICES_CHANGED == 10, "history notices tag");
_Static_assert(offsetof(MarmotEvent, GROUP_JOINED.account_id_hex) == 8, "body alignment");
_Static_assert(offsetof(MarmotEvent, GROUP_JOINED.group_id_hex) == 24, "group prefix");
_Static_assert(offsetof(MarmotEvent, GROUP_STATE_UPDATED.group_id_hex) == 24, "state prefix");
_Static_assert(offsetof(MarmotEvent, MESSAGE_RECEIVED.received.message.group_id_hex) == 32,
               "message prefix");
_Static_assert(offsetof(MarmotEvent, PROJECTION_UPDATED.update.update.group_id_hex) == 24,
               "projection prefix");
_Static_assert(offsetof(MarmotEvent, GROUP_EVENT.group_id_hex) == 24, "lifecycle prefix");
_Static_assert(offsetof(MarmotEvent, WELCOME_DELIVERY_PENDING.group_id_hex) == 24,
               "welcome prefix");
_Static_assert(offsetof(MarmotEvent, EPOCH_STALL_ESCALATED.group_id_hex) == 24, "stall prefix");
_Static_assert(offsetof(MarmotEvent, GROUP_CHANGE_SUPERSEDED.group_id_hex) == 24,
               "superseded prefix");

_Static_assert(sizeof(MarmotAppGroupRecord) == 280, "group record stride");
_Static_assert(offsetof(MarmotGroupDetails, members) == 280, "group members");
_Static_assert(offsetof(MarmotGroupDetails, members_len) == 288, "group member count");
_Static_assert(offsetof(MarmotGroupDetails, mls_state) == 296, "group MLS state");
_Static_assert(offsetof(MarmotAppGroupMlsState, convergence_parked) == 80, "parked sync");
_Static_assert(offsetof(MarmotGroupRecoveryStatus, rejoin_invitations) == 24, "rejoin offers");
_Static_assert(offsetof(MarmotGroupRecoveryStatus, rejoin_invitations_len) == 32, "rejoin count");
_Static_assert(sizeof(MarmotGroupRejoinInvitation) == 32, "rejoin stride");
_Static_assert(offsetof(MarmotGroupRejoinInvitation, welcomer_account_id_hex) == 8, "inviter");
_Static_assert(offsetof(MarmotGroupRejoinInvitation, epoch) == 16, "incoming epoch");
_Static_assert(offsetof(MarmotGroupRejoinInvitation, local_state_token) == 24, "rejoin token");
_Static_assert(offsetof(MarmotAppGroupMlsState, required_app_components) == 32,
               "required app components");
_Static_assert(offsetof(MarmotAppGroupMlsState, required_app_components_len) == 40,
               "required app component count");

_Static_assert(offsetof(MarmotGroupManagementState, can_enable_disbanding) == 30, "enable disbanding");
_Static_assert(offsetof(MarmotGroupManagementState, can_disband) == 31, "disband");
_Static_assert(offsetof(MarmotGroupManagementState, disband_request) == 48, "disband request");
_Static_assert(offsetof(MarmotDisbandRequest, tag) == 0, "disband tag");
_Static_assert(MARMOT_DISBAND_REQUEST_PENDING == 0, "pending disband");
_Static_assert(MARMOT_DISBAND_REQUEST_FAILED == 1, "failed disband");

_Static_assert(offsetof(MarmotRelayEndpointClassification, normalized_endpoint) == 8,
               "normalized relay URL");
_Static_assert(offsetof(MarmotRelayEndpointClassification, policy) == 16,
               "relay classification policy");
_Static_assert(sizeof(MarmotRelayEndpointClassificationList) == 16, "relay classification list");

/* Timeline media is now an outcome union, including rejected source slots. */
_Static_assert(sizeof(MarmotMediaAttachmentReference) == 104, "media reference stride");
_Static_assert(offsetof(MarmotMediaAttachmentReference, display_name) == 96, "media display name");
_Static_assert(sizeof(MarmotMediaAttachmentOutcome) == 120, "media outcome stride");
_Static_assert(sizeof(MarmotMediaUploadAttachmentResult) == 112, "media upload result stride");
_Static_assert(sizeof(MarmotMediaRecord) == 168, "media record stride");
_Static_assert(offsetof(MarmotMediaRecord, reference) == 40, "media record reference");
_Static_assert(offsetof(MarmotMediaRecord, caption) == 144, "media record caption");
_Static_assert(sizeof(MarmotAttachmentVerification) == 32, "attachment verification size");
_Static_assert(offsetof(MarmotAttachmentVerification, declared_media_type) == 8,
               "attachment declared type");
_Static_assert(offsetof(MarmotAttachmentVerification, open_class) == 20, "attachment open class");
_Static_assert(offsetof(MarmotAttachmentVerification, file_name) == 24, "attachment verified name");
_Static_assert(sizeof(MarmotAttachmentLocalAsset) == 24, "attachment local asset stride");
_Static_assert(offsetof(MarmotAttachmentLocalAsset, verification) == 16,
               "attachment local verification");
_Static_assert(sizeof(MarmotAttachmentHandoff) == 72, "attachment handoff size");
_Static_assert(offsetof(MarmotAttachmentHandoff, verification) == 40,
               "attachment handoff verification");
_Static_assert(sizeof(MarmotMediaDownloadResult) == 72, "media download result size");
_Static_assert(offsetof(MarmotMediaDownloadResult, verification) == 40,
               "media download verification");
_Static_assert(MARMOT_MEDIA_ATTACHMENT_OUTCOME_ACCEPTED == 0, "accepted tag");
_Static_assert(MARMOT_MEDIA_ATTACHMENT_OUTCOME_REJECTED == 1, "rejected tag");
_Static_assert(offsetof(MarmotMediaAttachmentOutcome, ACCEPTED.attachment_index) == 8,
               "accepted index");
_Static_assert(offsetof(MarmotMediaAttachmentOutcome, ACCEPTED.reference) == 16,
               "accepted reference");
_Static_assert(offsetof(MarmotMediaAttachmentOutcome, REJECTED.attachment_index) == 8,
               "rejected index");
_Static_assert(offsetof(MarmotMediaAttachmentOutcome, REJECTED.rejection.kind) == 16,
               "rejection kind");
_Static_assert(offsetof(MarmotMediaAttachmentOutcome, REJECTED.rejection.detail) == 24,
               "rejection detail");
_Static_assert(sizeof(MarmotTimelineMessageRecord) == 376, "timeline stride");
_Static_assert(offsetof(MarmotTimelineMessageRecord, media) == 224, "timeline media");
_Static_assert(offsetof(MarmotTimelineMessageRecord, poll) == 16, "timeline poll");
_Static_assert(offsetof(MarmotTimelineMessageRecord, group_system) == 240, "timeline system row");
_Static_assert(offsetof(MarmotTimelineMessageRecord, agent_item) == 248, "timeline agent item");
_Static_assert(offsetof(MarmotTimelineMessageRecord, agent_item_first_event_missing) == 256,
               "timeline missing agent event flag");
_Static_assert(offsetof(MarmotTimelineMessageRecord, thread) == 360, "timeline thread reference");
_Static_assert(offsetof(MarmotTimelineMessageRecord, body_quote_preview) == 368,
               "timeline body quote preview");
_Static_assert(sizeof(MarmotThreadReplyContext) == 40, "thread reply context");
_Static_assert(offsetof(MarmotThreadReplyContext, root_kind) == 24, "thread reply root kind");
_Static_assert(offsetof(MarmotThreadReplyContext, parent_kind) == 32, "thread reply parent kind");
_Static_assert(sizeof(MarmotAgentItem) == 112, "agent item size");
_Static_assert(offsetof(MarmotAgentItem, fields_json) == 56, "agent item fields");
_Static_assert(sizeof(MarmotPollType) == 4, "poll type width");
_Static_assert(MARMOT_POLL_TYPE_SINGLE_CHOICE == 0, "single-choice poll");
_Static_assert(MARMOT_POLL_TYPE_MULTIPLE_CHOICE == 1, "multiple-choice poll");
_Static_assert(sizeof(MarmotPollOptionResult) == 24, "poll option stride");
_Static_assert(sizeof(MarmotPollProjection) == 88, "poll projection stride");
_Static_assert(offsetof(MarmotPollProjection, poll_type) == 24, "poll type");
_Static_assert(offsetof(MarmotPollProjection, participants) == 32, "poll participants");
_Static_assert(offsetof(MarmotPollProjection, local_selection) == 40, "poll selection");
_Static_assert(offsetof(MarmotPollProjection, ends_at) == 72, "poll deadline");
_Static_assert(offsetof(MarmotPollProjection, open) == 80, "poll voting state");
_Static_assert(sizeof(MarmotTimelineReplyPreview) == 168, "reply preview stride");
_Static_assert(offsetof(MarmotTimelineReplyPreview, media) == 88, "reply preview media");
_Static_assert(offsetof(MarmotTimelineReplyPreview, thread) == 120, "reply preview thread");
_Static_assert(offsetof(MarmotTimelineReplyPreview, retention_expires_at) == 160,
               "reply preview expiry");

_Static_assert(sizeof(MarmotChatListMessagePreview) == 160, "chat preview stride");
_Static_assert(offsetof(MarmotPresentedChatRow, draft_version) == 0, "borrowed draft version");
_Static_assert(offsetof(MarmotPresentedChatRow, preview) == 8, "presented preview alignment");
_Static_assert(sizeof(MarmotPresentedChatRow) == 392, "presented row stride");
_Static_assert(sizeof(MarmotAuditLogSettings) == 1, "audit enable flag only");
_Static_assert(offsetof(MarmotClientOptions, store) == 16, "host secret store");
_Static_assert(offsetof(MarmotClientOptions, disable_public_avatar_acquisition) == 40,
               "avatar acquisition flag");
_Static_assert(sizeof(MarmotClientOptions) == 48, "client options stride");
_Static_assert(sizeof(MarmotGroupSystemEvent) == 104, "system event stride");
_Static_assert(sizeof(MarmotAppMessageRecord) == 184, "raw message stride");
_Static_assert(offsetof(MarmotAppMessageRecord, invalidated) == 176, "invalidated event");
_Static_assert(sizeof(MarmotChatNotificationSettings) == 56, "chat notification settings stride");
_Static_assert(MARMOT_STATUS_NIP46_ACCOUNT_BOUND == 143, "bound signer status");
_Static_assert(MARMOT_STATUS_NIP46_CLIENT_KEY_IN_USE == 144, "signer key status");
_Static_assert(MARMOT_STATUS_REFUSED == 145, "device group refusal status");
_Static_assert(MARMOT_HOST_PERFORMANCE_OPERATION_LINUX_STARTUP_BEFORE_VAULT == 6,
               "host operation order");
_Static_assert(sizeof(MarmotMemberResolutionOutcome) == 16, "member outcome stride");
_Static_assert(sizeof(MarmotGroupCreationResult) == 24, "creation result");
_Static_assert(sizeof(MarmotInviteMembersResult) == 24, "invite result");
_Static_assert(MARMOT_MEMBER_RESOLUTION_STATUS_INCOMPLETE == 6, "member status order");
_Static_assert(sizeof(MarmotAuditLogSource) == 24, "audit source");
_Static_assert(sizeof(MarmotAuditOtlpConfigV5) == 40, "audit v5 config");
_Static_assert(offsetof(MarmotAuditOtlpConfigV5, allow_loopback_dev) == 32, "audit loopback");

#define ABI_SIZE(type, n) _Static_assert(sizeof(Marmot##type) == n, #type " size")
#define ABI_OFFSET(type, field, n)                                                                 \
    _Static_assert(offsetof(Marmot##type, field) == n, #type "." #field)
#define ACCOUNT_EVENT(tag, body, n)                                                                \
    _Static_assert(MARMOT_EVENT_##tag == n, #tag " discriminant");                                 \
    ABI_OFFSET(Event, body.account_id_hex, 8);                                                     \
    ABI_OFFSET(Event, body.account_label, 16)

ACCOUNT_EVENT(LINKED_DEVICES_CHANGED, LINKED_DEVICES_CHANGED, 11);
ACCOUNT_EVENT(KEY_PACKAGE_REFRESH_OVERDUE_CHANGED, KEY_PACKAGE_REFRESH_OVERDUE_CHANGED, 12);
ACCOUNT_EVENT(UNRECOGNIZED_SIGN_INS_CHANGED, UNRECOGNIZED_SIGN_INS_CHANGED, 13);
ACCOUNT_EVENT(COMPROMISE_WARNING_CHANGED, COMPROMISE_WARNING_CHANGED, 14);
ACCOUNT_EVENT(PEER_PQ_KEY_ALERTS_CHANGED, PEER_PQ_KEY_ALERTS_CHANGED, 15);
ACCOUNT_EVENT(DEVICE_LINK_CHANGED, DEVICE_LINK_CHANGED, 16);
ACCOUNT_EVENT(RECOVERY_STATUS_CHANGED, RECOVERY_STATUS_CHANGED, 17);
ACCOUNT_EVENT(DEVICE_UNLINKED, DEVICE_UNLINKED, 18);
ACCOUNT_EVENT(CHAT_HISTORY_IMPORTS_CHANGED, CHAT_HISTORY_IMPORTS_CHANGED, 19);
_Static_assert(MARMOT_EVENT_RELAY_HEALTH_CHANGED == 20, "relay health tag");

ABI_SIZE(AccountSummary, 24);
ABI_OFFSET(AccountSummary, signed_out, 18);
ABI_OFFSET(AccountSummary, running, 19);
ABI_OFFSET(AccountSummary, unlinked, 20);
ABI_SIZE(LinkedDevice, 80);
ABI_SIZE(DeviceLinkEmoji, 16);
ABI_SIZE(NewDeviceLinkState, 24);
ABI_OFFSET(NewDeviceLinkState, COMPARING, 8);
ABI_OFFSET(NewDeviceLinkState, ENDED, 8);
ABI_SIZE(DeviceLinkPromptState, 24);
ABI_OFFSET(DeviceLinkPromptState, COMPARING, 8);
ABI_OFFSET(DeviceLinkPromptState, RATE_LIMITED, 8);
ABI_OFFSET(DeviceLinkPromptState, CANNOT_LINK, 8);
ABI_OFFSET(DeviceLinkPromptState, ADDED_ELSEWHERE, 8);
ABI_OFFSET(DeviceLinkPromptState, ENDED, 8);
_Static_assert(MARMOT_DEVICE_LINK_PROMPT_STATE_UPDATE_NEW_DEVICE == 10, "update new device tag");
_Static_assert(MARMOT_DEVICE_LINK_PROMPT_STATE_UPDATE_THIS_DEVICE == 11, "update this device tag");
ABI_SIZE(DeviceLinkPrompt, 48);
ABI_SIZE(DeviceGroupMoveView, 48);
ABI_SIZE(DeviceGroupMoveSibling, 24);
ABI_OFFSET(DeviceLinkSnapshot, new_device, 0);
ABI_OFFSET(DeviceLinkSnapshot, prompts, 8);
ABI_OFFSET(DeviceLinkSnapshot, prompts_len, 16);
ABI_OFFSET(DeviceLinkSnapshot, moves, 24);
ABI_OFFSET(DeviceLinkSnapshot, moves_len, 32);
ABI_OFFSET(DeviceLinkSnapshot, device_group_stalled, 40);
ABI_SIZE(UnrecognizedSignIn, 56);
ABI_OFFSET(UnrecognizedSignIn, other_pq_key, 49);
ABI_SIZE(CompromiseWarningItem, 32);
ABI_SIZE(PeerPqKeyAlert, 56);
ABI_OFFSET(PeerPqKeyAlert, leaf_index, 36);
ABI_OFFSET(PeerPqKeyAlert, first_seen_at, 48);
ABI_SIZE(PeerPqKeyAlertList, 16);
ABI_SIZE(AccountDevicesBlocker, 16);
ABI_SIZE(AccountDevicesReadiness, 32);
ABI_OFFSET(AccountDevicesReadiness, blocking_accounts, 16);
ABI_OFFSET(AccountDevicesReadiness, blocking_accounts_len, 24);
ABI_OFFSET(ChatClosedToLinkedDevicesList, len, 8);
_Static_assert(MARMOT_ACCOUNT_DEVICES_BLOCK_NEEDS_UPDATE == 0, "needs update tag");
_Static_assert(MARMOT_ACCOUNT_DEVICES_BLOCK_NEEDS_REPLACEMENT == 1, "replacement tag");
_Static_assert(MARMOT_ACCOUNT_DEVICES_BLOCK_DEVICE_LIMIT_EXCEEDED == 2, "device limit tag");
ABI_SIZE(ChatHistoryImportState, 32);
ABI_OFFSET(ChatHistoryImportState, RECEIVING, 8);
ABI_OFFSET(ChatHistoryImportState, IMPORTED, 8);
ABI_SIZE(ChatHistoryImport, 40);
ABI_SIZE(HistoryImportSource, 16);
ABI_SIZE(BackupHistorySource, 32);
ABI_SIZE(HistoryImportProvenance, 40);
ABI_OFFSET(HistoryImportProvenance, DEVICE, 8);
ABI_OFFSET(HistoryImportProvenance, BACKUP, 8);
ABI_OFFSET(TimelineMessageRecord, imported_from, 344);
ABI_OFFSET(TimelineMessageRecord, history_import_provenance, 352);
ABI_OFFSET(Event, GROUP_EVENT.group_id_hex, 24);
ABI_SIZE(GroupChangeNotDelivered, 48);
ABI_SIZE(SendSummary, 32);
ABI_OFFSET(GroupMutationResult, summary, 0);
ABI_SIZE(SignOutOutcome, 40);
ABI_SIZE(WipeOutcome, 72);
ABI_SIZE(LocalCleanupReport, 16);
ABI_SIZE(GroupLeaveFailure, 16);
ABI_SIZE(RelayFailure, 16);
ABI_SIZE(LocalSignerConfig, 24);
ABI_OFFSET(LocalSignerConfig, secret, 16);
ABI_SIZE(LocalSignerIdentity, 16);
ABI_OFFSET(LocalSignerIdentity, secret, 8);
ABI_SIZE(AttachmentLocalTarget, 24);
ABI_OFFSET(AttachmentLocalTarget, attachment_index, 16);
ABI_SIZE(AttachmentLocalAssetList, 16);
ABI_SIZE(MarkdownInline, 56);
ABI_OFFSET(MarkdownInline, LINK.verdict, 48);
ABI_OFFSET(MarkdownInline, AUTOLINK.verdict, 24);
ABI_SIZE(MarkdownLinkVerdict, 40);
ABI_OFFSET(MarkdownLinkVerdict, EXTERNAL.url, 8);
ABI_OFFSET(MarkdownLinkVerdict, EXTERNAL.confirmation_reasons_len, 32);

int main(void) {
    return 0;
}
