/// Shared service ports on a resolved backend host.
///
/// PowerSync and PostgREST cover the sync write/read path. [llmProxy] is the
/// shared OpenAI proxy (port 3002 on the home stack). Apps can still call
/// [BackendEndpoints.urlFor] for one-off services (e.g. tile proxy).
class const SyncPorts({
  required final int powersync,
  required final int postgrest,
  required final int llmProxy,
}) {
  @override
  bool operator ==(Object other) =>
      other is SyncPorts &&
      other.powersync == powersync &&
      other.postgrest == postgrest &&
      other.llmProxy == llmProxy;

  @override
  int get hashCode => Object.hash(powersync, postgrest, llmProxy);
}

/// Turns a resolved host into concrete service base URLs.
///
/// Holds no resolution logic — it is a pure value object built from a host and
/// [SyncPorts].
class const BackendEndpoints({
  required final String host,
  required final SyncPorts ports,
  final String scheme = 'http',
}) {
  String get powersyncUrl => urlFor(ports.powersync);

  String get postgrestUrl => urlFor(ports.postgrest);

  String get llmProxyUrl => urlFor(ports.llmProxy);

  String urlFor(int port) => '$scheme://$host:$port';

  @override
  bool operator ==(Object other) =>
      other is BackendEndpoints &&
      other.host == host &&
      other.ports == ports &&
      other.scheme == scheme;

  @override
  int get hashCode => Object.hash(host, ports, scheme);
}
