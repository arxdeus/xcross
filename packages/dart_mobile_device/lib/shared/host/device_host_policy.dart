abstract interface class DeviceHostPolicy {
  String get preparationDeniedMessage;
  String describeTunnelFailure(List<String> recent);
  String elevatedCommand(String arguments);
  Future<bool> lockdownTunnelLooksAlive();
}
