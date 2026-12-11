# transient-universe-tls
Secure communications for transient-universe. 

`initTLS` must be called before using any communication. Then any connection with other nodes is atempted to be secure. It is necessary a certificate and a key for the node at the folder where it is executed.  Certificate verification from calling nodes is disabled in this version, so encription of messages among nodes, and not verification is the goal initially.

upon initTLS has been called,  any `connect`  will try to establish a secure connection or will fail.

Connection from web nodes accept `https` requests. If a connection is secure, socket communications are encripted too.

In order to generate a self-signed certificate for testing, try the following:

     openssl genrsa -out key.pem 2048
     openssl req -new -key key.pem -out certificate.csr
     openssl x509 -req -in certificate.csr -signkey key.pem -out certificate.pem

## Mutual TLS

With `initTLSMutual cert key ca` both ends are verified: the node that is called and the one that calls must show a certificate signed by the authority in `ca`, valid for the host that each one says it is. It is optional: with `initTLS` or without TLS nothing changes.

     main = do
       initTLSMutual "node-cert.pem" "node-key.pem" "ca.pem"
       keep $ initNode app

* All the nodes of a cluster have to use it. The cookie is still required.
* Nothing is served in plain. Browsers use `https` and `wss`, and need no certificate.
* Calls to external `https` services are not affected.
* `getPeer` gives the verified host of the node at the other end, so a program can decide what each node can ask for:

       host <- local getPeer
       guard $ host == "admin.example.com"

The authority is your own: `ca-key.pem` signs the certificates and must be kept out of the nodes. With the certificate of a public authority anybody could join.

     openssl req -x509 -newkey rsa:2048 -nodes -keyout ca-key.pem -out ca.pem -days 3650 -subj "/CN=cluster"
     openssl req -newkey rsa:2048 -nodes -keyout node-key.pem -out node.csr -subj "/CN=host1"
     openssl x509 -req -in node.csr -CA ca.pem -CAkey ca-key.pem -CAcreateserial -days 365 -out node-cert.pem \
       -extfile <(printf "subjectAltName=DNS:host1\nbasicConstraints=CA:FALSE\n")

For a node known by its IP address use `subjectAltName=IP:10.0.0.1`. There are no revocation lists.
