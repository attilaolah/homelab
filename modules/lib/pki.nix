let
  pki = "/run/pki";
  tls = "${pki}/tls";
  tpm = "${pki}/tpm";
in {
  dir = pki;

  tls = let
    bn = "${tls}/tls";
  in {
    dir = tls;
    crt = "${bn}.crt";
    key = "${bn}.key";
  };

  acme = {
    dir = "${pki}/acme";
    port = 9000;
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

  step.dir = "/var/lib/step-ca";

  cluster.ca = {
    gen = "tls-ca";
    crt = "ca.crt";
    key = "ca.key";
  };
}
