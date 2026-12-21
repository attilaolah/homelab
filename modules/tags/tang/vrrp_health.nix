{
  systemd,
  writeShellApplication,
}:
writeShellApplication {
  name = "tang-vrrp-health";
  runtimeInputs = [systemd];
  text = builtins.readFile ./vrrp_health.sh;
}
