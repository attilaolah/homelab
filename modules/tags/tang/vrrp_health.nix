{
  systemd,
  writeShellApplication,
}:
writeShellApplication {
  name = "tang-vrrp-health";
  runtimeInputs = [systemd];
  text = ''
    systemctl is-active --quiet tangd.socket && systemctl is-active --quiet tcsd.service
  '';
}
