/// Shared PowerSync + PostgREST backend connection and sync infrastructure.
library;

export 'src/agent_api/agent_api_json.dart';
export 'src/agent_api/agent_api_server.dart';
export 'src/agent_api/agent_field.dart';
export 'src/agent_api/agent_value.dart';
export 'src/app/synced_app_launch.dart';
export 'src/config/dotenv_sync_bootstrap.dart';
export 'src/config/sync_config.dart';
export 'src/connection/configurable_connector.dart';
export 'src/connection/powersync_connection_controller.dart';
export 'src/connection/powersync_jwt.dart';
export 'src/connection/sync_lifecycle.dart';
export 'src/connection/unreachable_backend.dart';
export 'src/database/powersync_database_manager.dart';
export 'src/database/powersync_soft_delete.dart';
export 'src/database/powersync_upsert.dart';
export 'src/database/purge_foreign_crud.dart';
export 'src/database/real_data_snapshot.dart';
export 'src/feedback/app_feedback.dart';
export 'src/feedback/attached_picture.dart';
export 'src/feedback/clipboard_picture_attacher.dart';
export 'src/feedback/e_app_with_feedback.dart';
export 'src/feedback/feedback_button.dart';
export 'src/feedback/feedback_composer.dart';
export 'src/feedback/feedback_follow_up.dart';
export 'src/feedback/feedback_markup.dart';
export 'src/feedback/feedback_markup_editor.dart';
export 'src/feedback/feedback_outbox.dart';
export 'src/feedback/feedback_service.dart';
export 'src/feedback/marked_screenshot_view.dart';
export 'src/feedback/outgoing_feedback.dart';
export 'src/feedback/picture_clipboard.dart';
export 'src/feedback/send_feedback_anywhere.dart';
export 'src/host/backend_endpoints.dart';
export 'src/host/backend_host_resolver.dart'
    show BackendHostResolver, HostProbeOutcome, SocketTcpProbe, TcpProbe;
export 'src/host/route_checks.dart';
export 'src/llm/llm_errors.dart';
export 'src/llm/llm_proxy.dart';
export 'src/riverpod/sync_ensure.dart';
export 'src/riverpod/sync_providers.dart';
export 'src/status/connection_report.dart';
export 'src/status/sync_phase.dart';
export 'src/status/sync_status_caption.dart';
export 'src/status/sync_status_details.dart';
export 'src/ui/e_sync_connection_panel.dart';
export 'src/ui/e_sync_phase_icon.dart';
export 'src/upload/coalescing_batch_upload_strategy.dart';
export 'src/upload/postgrest_crud_uploader.dart'
    show
        ConflictOutcome,
        ConflictResolver,
        PostgrestConflict,
        PostgrestCrudUploader,
        ThrowingConflictResolver;
export 'src/upload/tiered_batch_upload_strategy.dart';
export 'src/upload/upload_strategy.dart';
