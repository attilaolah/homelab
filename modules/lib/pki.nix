let
  lib = "/var/lib";
  pki = "/run/pki";
  tls = "${pki}/tls";
  tpm = "${lib}/pki/tpm";
in {
  dir = pki;

  tls = let
    bn = "${tls}/tls";
  in {
    dir = tls;
    crt = "${bn}.crt";
    key = "${bn}.key";
  };

  tpm = {
    dir = tpm;
    ca = let
      bn = "${tpm}/ca";
    in {
      crt = "${bn}.crt";
      key = "${bn}.key";
      csr = "${bn}.csr";
    };
  };

  cluster.ca = {
    gen = "tls-ca";
    crt = "ca.crt";
    key = "ca.key";
  };
}
