/// The sync layer that needs no Flutter, for programs compiled by plain Dart.
/// Keep every export here free of Flutter imports.
library;

export 'src/config/home_server_env.dart';
export 'src/config/sync_config.dart';
export 'src/connection/configurable_connector.dart';
export 'src/connection/powersync_connection_controller.dart';
export 'src/connection/postgrest_client.dart';
export 'src/connection/sign_in_refused.dart';
export 'src/connection/sync_token_signer.dart';
export 'src/connection/unreachable_backend.dart';
export 'src/database/powersync_database_manager.dart';
export 'src/database/powersync_soft_delete.dart';
export 'src/database/powersync_upsert.dart';
export 'src/database/purge_foreign_crud.dart';
export 'src/host/backend_endpoints.dart';
export 'src/host/backend_host_resolver.dart'
    show BackendHostResolver, HostProbeOutcome, SocketTcpProbe, TcpProbe;
export 'src/host/route_checks.dart';
export 'src/llm/llm_errors.dart';
export 'src/llm/llm_proxy.dart';
export 'src/riverpod/sync_connection_providers.dart';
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
