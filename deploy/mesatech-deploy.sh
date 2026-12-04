#!/usr/bin/env bash
# =============================================================================
# mesatech-deploy.sh — Levanta MesaTech Cloud completo en un laboratorio AWS Academy
#
#   React(EC2) -> API Gateway -> BFF(EC2) -> Catálogo(EC2) -> RDS Catálogo
#                                         -> Solicitudes(EC2) -> RDS Solicitudes
#   Catálogo -> RabbitMQ(EC2) -> Solicitudes        Catálogo/Solicitudes <-> Kafka(EC2)
#
# Uso:
#   cp config.env.example config.env && nano config.env     (al menos ADMIN_CIDR)
#   ./mesatech-deploy.sh up        crea todo (se puede repetir: salta lo ya creado)
#   ./mesatech-deploy.sh status    IPs, endpoints y URLs
#   ./mesatech-deploy.sh check     pruebas rápidas de humo
#   ./mesatech-deploy.sh render    genera los user-data en ./rendered (sin tocar AWS)
#   ./mesatech-deploy.sh fix-routes agrega las rutas del API que falten (no cambia la URL)
#   ./mesatech-deploy.sh redo-api  borra y recrea solo el API Gateway
#   ./mesatech-deploy.sh admin-ip X  cambia la IP con acceso a SSH y paneles (X = 1.2.3.4/32, o 0.0.0.0/0 = todos)
#   ./mesatech-deploy.sh destroy   borra todo (conserva la Elastic IP de React)
#
# Requiere: AWS CLI v2 con credenciales del lab activas (CloudShell ya las trae).
# =============================================================================
set -Eeuo pipefail
shopt -u patsub_replacement 2>/dev/null || true
cd "$(dirname "${BASH_SOURCE[0]}")"

[ -f config.env ] && . ./config.env

# ----------------------------- Configuración ---------------------------------
: "${REGION:=us-east-1}"
: "${PROJECT:=mesatech}"
: "${KEY_NAME:=clave-mesatech}"
: "${ADMIN_CIDR:=}"                       # TU IP pública /32 (obligatorio)
: "${BFF_INGRESS_CIDR:=0.0.0.0/0}"        # API Gateway (HTTP API) no tiene IP fija
: "${REPO_URL:=https://github.com/Panchisco17/kafka-mesatech.git}"
: "${REPO_BRANCH:=main}"

: "${TYPE_BFF:=t3.micro}"
: "${TYPE_CATALOGO:=t3.micro}"
: "${TYPE_SOLICITUDES:=t3.micro}"
: "${TYPE_RABBIT:=t3.micro}"
: "${TYPE_KAFKA:=t3.micro}"      # capa gratuita; Kafka+ZK+UI van ajustados de memoria (ver heaps)
: "${TYPE_REACT:=t3.micro}"
: "${RDS_CLASS:=db.t4g.micro}"
: "${RDS_STORAGE_GB:=20}"

: "${REACT_EIP_ALLOC:=}"                  # eipalloc-... de la Elastic IP de React
: "${API_STAGE:=desarrollo}"
: "${TENANT_ID:=fe70fa16-a45c-4810-b613-80f2842db999}"
: "${API_APP_ID:=97fd6d32-e248-449e-9862-b31ee3e937ec}"
: "${KAFKA_TOPICS:=solicitud.creada solicitud.estado-cambiado prioridad.nombre-cambiado}"
: "${RABBIT_IMAGE:=rabbitmq:3.13-management}"

export AWS_DEFAULT_REGION="$REGION" AWS_PAGER=""
UD_DIR=$(mktemp -d)                      # user-data con claves: se borra siempre al salir
trap 'rm -rf "$UD_DIR"' EXIT
STATE=".${PROJECT}-state.env"
SECRETS="secrets.env"

# Rutas publicadas en API Gateway (derivadas de los controllers del BFF).
# Si agregan endpoints nuevos, agréguenlos aquí y ejecuten: ./mesatech-deploy.sh redo-api
ROUTES=(
  "GET /api/v1/solicitudes"
  "POST /api/v1/solicitudes"
  "GET /api/v1/solicitudes/{id}"
  "PUT /api/v1/solicitudes/{id}"
  "DELETE /api/v1/solicitudes/{id}"
  "GET /api/v1/solicitudes/usuario/{email}"
  "PUT /api/v1/solicitudes/{id}/estado"
  "PUT /api/v2/solicitudes/{id}/estado"
  "GET /api/v1/productos"
  "POST /api/v1/productos"
  "GET /api/v1/productos/{id}"
  "PUT /api/v1/productos/{id}"
  "DELETE /api/v1/productos/{id}"
  "GET /api/v2/productos"
  "GET /api/v1/categorias"
  "POST /api/v1/categorias"
  "GET /api/v1/prioridades"
  "PUT /api/v1/prioridades/{id}"
)

# ------------------------------- Utilidades ----------------------------------
log() { printf '\033[1;34m[%s]\033[0m %s\n' "$(date +%H:%M:%S)" "$*"; }
warn() { printf '\033[1;33mAVISO:\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

st_set() { # clave valor
  { grep -v "^$1=" "$STATE" 2>/dev/null || true; echo "$1=$2"; } >"$STATE.tmp"
  mv "$STATE.tmp" "$STATE"
}
st_load() { if [ -f "$STATE" ]; then . "$STATE"; fi; }

gen() { openssl rand -hex 12; }
load_secrets() {
  if [ ! -f "$SECRETS" ]; then
    {
      echo "DB_PASSWORD=$(gen)"
      echo "RABBIT_ADMIN_PASS=$(gen)"
      echo "RABBIT_CATALOGO_PASS=$(gen)"
      echo "RABBIT_SOLICITUDES_PASS=$(gen)"
    } >"$SECRETS"
    chmod 600 "$SECRETS"
    log "Contraseñas generadas en $SECRETS (NO lo subas a GitHub)."
  fi
  . "$SECRETS"
}

# Sustituye @@CLAVE@@ en stdin por los pares CLAVE=valor recibidos.
render() {
  local t kv k v
  t=$(cat)
  for kv in "$@"; do k=${kv%%=*}; v=${kv#*=}; t=${t//@@$k@@/$v}; done
  printf '%s\n' "$t"
}

# ----------------------- Plantillas de user-data (en la EC2) -----------------
ud_prelude() { cat <<'EOF'
#!/bin/bash
set -Eeuo pipefail
exec > >(tee /var/log/mesatech-userdata.log | logger -t mesatech -s 2>/dev/console) 2>&1
trap 'echo "MESATECH-FAILED linea $LINENO"' ERR
export DEBIAN_FRONTEND=noninteractive
# cloud-init no define HOME y mvnw/npm lo necesitan
export HOME=/root
cd /root
APT="apt-get -o DPkg::Lock::Timeout=600 -y"
imds() { local t; t=$(curl -sS -X PUT http://169.254.169.254/latest/api/token -H 'X-aws-ec2-metadata-token-ttl-seconds: 300'); curl -sS -H "X-aws-ec2-metadata-token: $t" "http://169.254.169.254/latest/meta-data/$1"; }
# Si la EC2 recibirá una Elastic IP, espera a que se asocie: el cambio de IP corta descargas en curso
WAIT_IP="@@WAIT_IP@@"
if [ -n "$WAIT_IP" ]; then
  for i in $(seq 60); do [ "$(imds public-ipv4 2>/dev/null || true)" = "$WAIT_IP" ] && break; sleep 5; done
fi
# Swap de 2 GB: las t3.micro/small necesitan ayuda para compilar Maven/Node
fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
echo '/swapfile none swap sw 0 0' >> /etc/fstab
$APT update
$APT install curl ca-certificates git unzip
PRIVATE_IP=$(imds local-ipv4)
EOF
}

ud_docker() { cat <<'EOF'
# Docker Engine + plugin Compose desde el repositorio oficial de Docker
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
$APT update
$APT install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
usermod -aG docker ubuntu
docker --version
docker compose version
EOF
}

ud_java_body() { cat <<'EOF'
$APT install openjdk-17-jdk-headless
java -version
git clone --depth 1 --branch "@@BRANCH@@" "@@REPO@@" /opt/mesatech-src
cd "/opt/mesatech-src/Backend - MesaTech/@@MODULE@@"
chmod +x mvnw
MAVEN_OPTS="-Xmx700m" ./mvnw -B -q -DskipTests package
mkdir -p /opt/app /etc/mesatech
cp target/*.jar /opt/app/app.jar
cat >/etc/mesatech/app.env <<'ENVEOF'
@@ENVLINES@@
ENVEOF
chmod 600 /etc/mesatech/app.env
cat >/etc/systemd/system/mesatech.service <<'UNIT'
[Unit]
Description=MesaTech @@SVC@@
After=network-online.target
Wants=network-online.target

[Service]
User=ubuntu
EnvironmentFile=/etc/mesatech/app.env
WorkingDirectory=/opt/app
ExecStart=/usr/bin/java -Xms128m -Xmx@@HEAP@@m -jar /opt/app/app.jar
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
chown -R ubuntu:ubuntu /opt/app
systemctl daemon-reload
systemctl enable --now mesatech
for i in $(seq 60); do ss -ltn | grep -q ":@@PORT@@ " && break; sleep 5; done
ss -ltn | grep -q ":@@PORT@@ " || { echo "MESATECH-FAILED: @@SVC@@ no escucha en @@PORT@@ (journalctl -u mesatech)"; exit 1; }
EOF
}

ud_rabbit_body() { cat <<'EOF'
install -d -o ubuntu -g ubuntu /home/ubuntu/rabbitmq-lab
cd /home/ubuntu/rabbitmq-lab
cat > compose.yaml <<'YAML'
services:
  rabbitmq:
    image: @@RABBIT_IMAGE@@
    container_name: rabbitmq
    hostname: rabbitmq-mesatech
    restart: unless-stopped
    ports:
      - "5672:5672"
      - "15672:15672"
    environment:
      RABBITMQ_DEFAULT_USER: ${RABBITMQ_DEFAULT_USER}
      RABBITMQ_DEFAULT_PASS: ${RABBITMQ_DEFAULT_PASS}
    volumes:
      - rabbitmq_data:/var/lib/rabbitmq

volumes:
  rabbitmq_data:
YAML
cat > .env <<'ENVF'
RABBITMQ_DEFAULT_USER=admin_mesatech
RABBITMQ_DEFAULT_PASS=@@RABBIT_ADMIN_PASS@@
CATALOGO_PASS=@@RABBIT_CATALOGO_PASS@@
SOLICITUDES_PASS=@@RABBIT_SOLICITUDES_PASS@@
ENVF
cat > .env.example <<'ENVF'
RABBITMQ_DEFAULT_USER=admin_mesatech
RABBITMQ_DEFAULT_PASS=cambiar
CATALOGO_PASS=cambiar
SOLICITUDES_PASS=cambiar
ENVF
chmod 600 .env
cat > provision.sh <<'PROV'
#!/usr/bin/env bash
# Crea vhost, usuarios, permisos, exchange, cola y binding de MesaTech (idempotente).
set -euo pipefail
cd "$(dirname "$0")"
set -a; . ./.env; set +a
API=http://localhost:15672/api
A=(-fsS -u "$RABBITMQ_DEFAULT_USER:$RABBITMQ_DEFAULT_PASS" -H 'content-type: application/json')
curl "${A[@]}" -X PUT "$API/vhosts/mesatech"
curl "${A[@]}" -X PUT "$API/users/usr_catalogo"    -d "{\"password\":\"$CATALOGO_PASS\",\"tags\":\"\"}"
curl "${A[@]}" -X PUT "$API/users/usr_solicitudes" -d "{\"password\":\"$SOLICITUDES_PASS\",\"tags\":\"\"}"
# Permisos solo sobre el vhost mesatech; sin tags de administración.
for u in usr_catalogo usr_solicitudes; do
  curl "${A[@]}" -X PUT "$API/permissions/mesatech/$u" -d '{"configure":".*","write":".*","read":".*"}'
done
curl "${A[@]}" -X PUT "$API/exchanges/mesatech/catalogo.exchange" -d '{"type":"direct","durable":true,"auto_delete":false,"internal":false}'
curl "${A[@]}" -X PUT "$API/queues/mesatech/solicitudes.catalogo.queue" -d '{"durable":true,"auto_delete":false}'
curl "${A[@]}" -X POST "$API/bindings/mesatech/e/catalogo.exchange/q/solicitudes.catalogo.queue" -d '{"routing_key":"categoria.creada"}'
curl "${A[@]}" "$API/definitions/mesatech" -o definitions-mesatech.json
echo "RabbitMQ provisionado. Definiciones exportadas a definitions-mesatech.json"
PROV
chmod +x provision.sh
chown -R ubuntu:ubuntu /home/ubuntu/rabbitmq-lab
docker compose config --quiet
docker compose pull
docker compose up -d
docker compose ps
set -a; . ./.env; set +a
for i in $(seq 60); do curl -fsS -u "$RABBITMQ_DEFAULT_USER:$RABBITMQ_DEFAULT_PASS" http://localhost:15672/api/overview >/dev/null 2>&1 && break; sleep 5; done
./provision.sh
chown ubuntu:ubuntu definitions-mesatech.json .env
EOF
}

ud_kafka_body() { cat <<'EOF'
install -d -o ubuntu -g ubuntu /home/ubuntu/kafka
cd /home/ubuntu/kafka
cat > docker-compose.yml <<'YAML'
name: kafka-lab
services:
  zookeeper:
    image: confluentinc/cp-zookeeper:7.9.0
    container_name: zookeeper
    hostname: zookeeper
    restart: unless-stopped
    environment:
      ZOOKEEPER_CLIENT_PORT: 2181
      ZOOKEEPER_TICK_TIME: 2000
      KAFKA_HEAP_OPTS: "-Xms128M -Xmx128M"
    volumes:
      - zookeeper_data:/var/lib/zookeeper/data
      - zookeeper_log:/var/lib/zookeeper/log
    healthcheck:
      test: ["CMD-SHELL", "cub zk-ready zookeeper:2181 30"]
      interval: 15s
      timeout: 10s
      retries: 5
      start_period: 20s
    networks: [kafka_network]

  kafka:
    image: confluentinc/cp-kafka:7.9.0
    container_name: kafka
    hostname: kafka
    restart: unless-stopped
    depends_on:
      zookeeper:
        condition: service_healthy
    ports:
      - "9092:9092"
    environment:
      KAFKA_BROKER_ID: 1
      KAFKA_ZOOKEEPER_CONNECT: "zookeeper:2181"
      KAFKA_LISTENERS: "INTERNAL://0.0.0.0:29092,EXTERNAL://0.0.0.0:9092"
      # EXTERNAL = IP privada de esta EC2 (los microservicios están en la misma VPC)
      KAFKA_ADVERTISED_LISTENERS: "INTERNAL://kafka:29092,EXTERNAL://__PRIVATE_IP__:9092"
      KAFKA_LISTENER_SECURITY_PROTOCOL_MAP: "INTERNAL:PLAINTEXT,EXTERNAL:PLAINTEXT"
      KAFKA_INTER_BROKER_LISTENER_NAME: "INTERNAL"
      KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR: 1
      KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR: 1
      KAFKA_TRANSACTION_STATE_LOG_MIN_ISR: 1
      KAFKA_GROUP_INITIAL_REBALANCE_DELAY_MS: 0
      # Los tópicos se crean explícitamente (3 particiones); un nombre mal escrito falla en vez de crear otro
      KAFKA_AUTO_CREATE_TOPICS_ENABLE: "false"
      KAFKA_NUM_PARTITIONS: 3
      KAFKA_DEFAULT_REPLICATION_FACTOR: 1
      KAFKA_LOG_RETENTION_HOURS: 168
      KAFKA_HEAP_OPTS: "-Xms256M -Xmx384M"
    volumes:
      - kafka_data:/var/lib/kafka/data
    healthcheck:
      test: ["CMD-SHELL", "cub kafka-ready -b localhost:29092 1 30"]
      interval: 15s
      timeout: 10s
      retries: 5
      start_period: 40s
    networks: [kafka_network]

  kafka-ui:
    image: provectuslabs/kafka-ui:v0.7.2
    container_name: kafka-ui
    restart: unless-stopped
    depends_on:
      kafka:
        condition: service_healthy
    ports:
      - "8080:8080"
    environment:
      KAFKA_CLUSTERS_0_NAME: "kafka-local"
      KAFKA_CLUSTERS_0_BOOTSTRAPSERVERS: "kafka:29092"
      KAFKA_CLUSTERS_0_ZOOKEEPER: "zookeeper:2181"
      DYNAMIC_CONFIG_ENABLED: "false"
      JAVA_OPTS: "-Xms64m -Xmx192m"
    networks: [kafka_network]

volumes:
  zookeeper_data:
  zookeeper_log:
  kafka_data:

networks:
  kafka_network:
    driver: bridge
YAML
sed -i "s/__PRIVATE_IP__/$PRIVATE_IP/" docker-compose.yml
chown -R ubuntu:ubuntu /home/ubuntu/kafka
docker compose config --quiet
docker compose pull
docker compose up -d
for i in $(seq 60); do docker exec kafka kafka-topics --bootstrap-server localhost:29092 --list >/dev/null 2>&1 && break; sleep 5; done
for t in @@KAFKA_TOPICS@@; do
  docker exec kafka kafka-topics --bootstrap-server localhost:29092 --create --if-not-exists --topic "$t" --partitions 3 --replication-factor 1
done
docker exec kafka kafka-topics --bootstrap-server localhost:29092 --describe | tee /home/ubuntu/kafka/topics-describe.txt
EOF
}

ud_react_body() { cat <<'EOF'
curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
$APT install nodejs nginx openssl
node --version
git clone --depth 1 --branch "@@BRANCH@@" "@@REPO@@" /opt/mesatech-src
cd "/opt/mesatech-src/Frontend - MesaTech"
# Apunta React a este host (MSAL) y al API Gateway nuevo
sed -i -E 's|redirectUri: *"[^"]*"|redirectUri: "https://@@REACT_HOST@@"|' src/authConfig.js
sed -i -E 's|https://[a-z0-9]+\.execute-api\.[a-z0-9-]+\.amazonaws\.com/[A-Za-z0-9_-]+|@@API_BASE@@|' src/App.js
grep -n 'redirectUri' src/authConfig.js
grep -n 'execute-api' src/App.js
# npm ci exige package.json y package-lock.json idénticos; si no lo están, cae a npm install
npm ci --no-audit --no-fund || { echo "npm ci falló; reintentando con npm install"; npm install --no-audit --no-fund; }
GENERATE_SOURCEMAP=false CI=false NODE_OPTIONS=--max-old-space-size=1024 npm run build
mkdir -p /var/www/mesatech
cp -r build/. /var/www/mesatech/
# Certificado autofirmado (el navegador mostrará una advertencia la primera vez)
openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
  -keyout /etc/ssl/private/mesatech.key -out /etc/ssl/certs/mesatech.crt \
  -subj "/CN=@@REACT_HOST@@" -addext "subjectAltName=DNS:@@REACT_HOST@@"
cat >/etc/nginx/sites-available/mesatech <<'NGINX'
server {
    listen 80 default_server;
    server_name _;
    return 301 https://$host$request_uri;
}
server {
    listen 443 ssl default_server;
    server_name _;
    ssl_certificate     /etc/ssl/certs/mesatech.crt;
    ssl_certificate_key /etc/ssl/private/mesatech.key;
    root /var/www/mesatech;
    index index.html;
    location / { try_files $uri /index.html; }
}
NGINX
ln -sf /etc/nginx/sites-available/mesatech /etc/nginx/sites-enabled/mesatech
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl enable nginx
systemctl restart nginx
EOF
}

ud_end() { echo 'echo MESATECH-READY'; }

# Genera user-data de servicios Java:  archivo módulo servicio puerto heap "líneas env" [ip-elástica]
make_ud_java() {
  { ud_prelude; ud_java_body; ud_end; } |
    render "MODULE=$2" "SVC=$3" "PORT=$4" "HEAP=$5" "ENVLINES=$6" "WAIT_IP=${7:-}" "REPO=$REPO_URL" "BRANCH=$REPO_BRANCH" >"$1"
}

# ------------------------------- AWS helpers ---------------------------------
need_aws() {
  command -v aws >/dev/null || die "No encuentro AWS CLI."
  aws sts get-caller-identity >/dev/null 2>&1 || die "Credenciales AWS inválidas o lab apagado (¿Start Lab / credenciales expiradas?)."
}

mk_sg() { # nombre descripción -> id
  local id
  id=$(aws ec2 describe-security-groups --filters "Name=group-name,Values=$1" "Name=vpc-id,Values=$VPC_ID" \
    --query 'SecurityGroups[0].GroupId' --output text)
  if [ "$id" = "None" ]; then
    id=$(aws ec2 create-security-group --group-name "$1" --description "$2" --vpc-id "$VPC_ID" \
      --tag-specifications "ResourceType=security-group,Tags=[{Key=Name,Value=sg-${1%-sg}},{Key=Project,Value=$PROJECT}]" \
      --query GroupId --output text)
  fi
  echo "$id"
}
authorize() { # sg puerto (cidr|sg) valor
  local out
  if [ "$3" = cidr ]; then
    out=$(aws ec2 authorize-security-group-ingress --group-id "$1" --protocol tcp --port "$2" --cidr "$4" 2>&1) ||
      { [[ $out == *InvalidPermission.Duplicate* ]] || die "$out"; }
  else
    out=$(aws ec2 authorize-security-group-ingress --group-id "$1" --protocol tcp --port "$2" --source-group "$4" 2>&1) ||
      { [[ $out == *InvalidPermission.Duplicate* ]] || die "$out"; }
  fi
}

find_instance() { # nombre -> id o vacío
  aws ec2 describe-instances --filters "Name=tag:Name,Values=$1" \
    "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].InstanceId' --output text
}
priv_ip() { aws ec2 describe-instances --instance-ids "$1" --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text; }

launch() { # nombre tipo sg userdata disco_gb -> id
  local id
  id=$(find_instance "$1")
  if [ -n "$id" ]; then log "EC2 $1 ya existe ($id)" >&2; echo "$id"; return; fi
  log "Lanzando $1 ($2)..." >&2
  id=$(aws ec2 run-instances --image-id "$AMI" --instance-type "$2" --key-name "$KEY_NAME" \
    --security-group-ids "$3" --subnet-id "$SUBNET_ID" --user-data "file://$4" \
    --block-device-mappings "DeviceName=/dev/sda1,Ebs={VolumeSize=$5,VolumeType=gp3}" \
    --metadata-options HttpTokens=required,HttpEndpoint=enabled \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$1},{Key=Project,Value=$PROJECT}]" \
    --query 'Instances[0].InstanceId' --output text)
  aws ec2 wait instance-running --instance-ids "$id"
  echo "$id"
}

# --------------------------------- Pasos -------------------------------------
step_prereq() {
  need_aws
  [ -n "$ADMIN_CIDR" ] || die "Define ADMIN_CIDR en config.env: tu IP pública con /32 (ábrela desde TU PC en https://checkip.amazonaws.com). Si lo corres desde CloudShell, esa IP NO es la tuya."
  [[ "$ADMIN_CIDR" == */32 || "$ADMIN_CIDR" == 0.0.0.0/0 ]] || die "ADMIN_CIDR debe terminar en /32 (ej. 190.1.2.3/32) o ser 0.0.0.0/0."
  [ "$ADMIN_CIDR" != 0.0.0.0/0 ] || warn "ADMIN_CIDR=0.0.0.0/0: SSH y paneles (RabbitMQ, Kafka UI, que no tiene clave) quedan abiertos a todo internet. Úsalo solo para una demo y luego ciérralo con: ./mesatech-deploy.sh admin-ip TU_IP/32"
  load_secrets
  st_load
  ADMIN_CIDR=${ADMIN_CIDR_CUR:-$ADMIN_CIDR}   # si cambiaste la IP con admin-ip, manda esa

  VPC_ID=$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)
  [ "$VPC_ID" != "None" ] || die "No hay VPC por defecto en $REGION."
  read -r -a SUBNETS <<<"$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" Name=default-for-az,Values=true \
    --query 'Subnets[].SubnetId' --output text)"
  [ "${#SUBNETS[@]}" -ge 2 ] || die "Se necesitan al menos 2 subnets por defecto (RDS exige 2 AZ)."
  SUBNET_ID=${SUBNETS[0]}

  AMI=$(aws ssm get-parameter --name /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id \
    --query Parameter.Value --output text 2>/dev/null ||
    aws ec2 describe-images --owners 099720109477 \
      --filters 'Name=name,Values=ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*' 'Name=state,Values=available' \
      --query 'sort_by(Images,&CreationDate)[-1].ImageId' --output text)
  [[ "$AMI" == ami-* ]] || die "No pude resolver la AMI de Ubuntu 24.04."
  log "VPC $VPC_ID | subnet $SUBNET_ID | AMI $AMI"

  if ! aws ec2 describe-key-pairs --key-names "$KEY_NAME" >/dev/null 2>&1; then
    log "Creando key pair $KEY_NAME -> $KEY_NAME.pem"
    aws ec2 create-key-pair --key-name "$KEY_NAME" --query KeyMaterial --output text >"$KEY_NAME.pem"
    chmod 400 "$KEY_NAME.pem"
  elif [ ! -f "$KEY_NAME.pem" ]; then
    warn "El key pair $KEY_NAME existe en AWS pero no tienes $KEY_NAME.pem aquí: no podrás entrar por SSH."
  fi
}

eip_get() { # CLAVE -> allocation-id (vacío si AWS no deja crear más Elastic IP)
  local var=EIP_$1_ALLOC id
  id=${!var:-}
  if [ -z "$id" ]; then
    id=$(aws ec2 allocate-address --domain vpc \
      --tag-specifications "ResourceType=elastic-ip,Tags=[{Key=Name,Value=eip-$PROJECT-${1,,}},{Key=Project,Value=$PROJECT}]" \
      --query AllocationId --output text 2>/dev/null) || { warn "No pude crear Elastic IP para $1 (límite de la cuenta). Esa EC2 usará IP pública normal."; return 0; }
    st_set "$var" "$id"
  fi
  echo "$id"
}
eip_ip() { [ -z "$1" ] || aws ec2 describe-addresses --allocation-ids "$1" --query 'Addresses[0].PublicIp' --output text; }
assoc() { # instancia allocation-id
  [ -z "$2" ] || aws ec2 associate-address --instance-id "$1" --allocation-id "$2" --allow-reassociation >/dev/null
}

step_eips() {
  # React: la Elastic IP que ya creaste (REACT_EIP_ALLOC); si no la das, se crea una nueva
  [ -z "$REACT_EIP_ALLOC" ] || EIP_REACT_ALLOC=$REACT_EIP_ALLOC
  EIP_REACT_ALLOC=$(eip_get REACT)
  REACT_EIP_ALLOC=$EIP_REACT_ALLOC
  EIP_BFF_ALLOC=$(eip_get BFF); EIP_RABBIT_ALLOC=$(eip_get RABBIT); EIP_KAFKA_ALLOC=$(eip_get KAFKA)
  EIP_CATALOGO_ALLOC=$(eip_get CATALOGO); EIP_SOLICITUDES_ALLOC=$(eip_get SOLICITUDES)
  REACT_IP=$(eip_ip "$EIP_REACT_ALLOC"); BFF_IP=$(eip_ip "$EIP_BFF_ALLOC")
  RABBIT_PUB=$(eip_ip "$EIP_RABBIT_ALLOC"); KAFKA_PUB=$(eip_ip "$EIP_KAFKA_ALLOC")
  CAT_PUB=$(eip_ip "$EIP_CATALOGO_ALLOC"); SOL_PUB=$(eip_ip "$EIP_SOLICITUDES_ALLOC")
  [ -n "$REACT_IP" ] && [ -n "$BFF_IP" ] || die "React y BFF necesitan Elastic IP (revisa el límite de Elastic IP del lab)."
  REACT_HOST="ec2-${REACT_IP//./-}.compute-1.amazonaws.com"
  [ "$REGION" = us-east-1 ] || REACT_HOST="ec2-${REACT_IP//./-}.$REGION.compute.amazonaws.com"
  log "Elastic IP -> React $REACT_IP | BFF $BFF_IP | RabbitMQ ${RABBIT_PUB:--} | Kafka ${KAFKA_PUB:--} | Catálogo ${CAT_PUB:--} | Solicitudes ${SOL_PUB:--}"
}

step_network() {
  SG_REACT=$(mk_sg react-sg "MesaTech React"); SG_BFF=$(mk_sg bff-sg "MesaTech BFF")
  SG_CAT=$(mk_sg catalogo-sg "MesaTech Catalogo"); SG_SOL=$(mk_sg solicitudes-sg "MesaTech Solicitudes")
  SG_RABBIT=$(mk_sg rabbitmq-sg "MesaTech RabbitMQ"); SG_KAFKA=$(mk_sg kafka-sg "MesaTech Kafka")
  SG_RDS_CAT=$(mk_sg rds-catalogo-sg "RDS Catalogo"); SG_RDS_SOL=$(mk_sg rds-solicitudes-sg "RDS Solicitudes")
  local g
  for g in "$SG_REACT" "$SG_BFF" "$SG_CAT" "$SG_SOL" "$SG_RABBIT" "$SG_KAFKA"; do authorize "$g" 22 cidr "$ADMIN_CIDR"; done
  authorize "$SG_REACT" 80 cidr 0.0.0.0/0
  authorize "$SG_REACT" 443 cidr 0.0.0.0/0
  authorize "$SG_BFF" 8080 cidr "$BFF_INGRESS_CIDR"
  authorize "$SG_CAT" 8082 sg "$SG_BFF";  authorize "$SG_CAT" 8082 cidr "$ADMIN_CIDR"
  authorize "$SG_SOL" 8081 sg "$SG_BFF";  authorize "$SG_SOL" 8081 cidr "$ADMIN_CIDR"
  authorize "$SG_RABBIT" 5672 sg "$SG_CAT"; authorize "$SG_RABBIT" 5672 sg "$SG_SOL"
  authorize "$SG_RABBIT" 15672 cidr "$ADMIN_CIDR"
  authorize "$SG_KAFKA" 9092 sg "$SG_CAT";  authorize "$SG_KAFKA" 9092 sg "$SG_SOL"
  authorize "$SG_KAFKA" 8080 cidr "$ADMIN_CIDR"           # Kafka UI (sin usuario/clave: solo tu IP)
  authorize "$SG_RDS_CAT" 3306 sg "$SG_CAT"
  authorize "$SG_RDS_SOL" 3306 sg "$SG_SOL"
  for v in SG_REACT SG_BFF SG_CAT SG_SOL SG_RABBIT SG_KAFKA SG_RDS_CAT SG_RDS_SOL; do st_set "$v" "${!v}"; done
  log "Security groups listos"
}

mk_rds() { # id basededatos sg
  if aws rds describe-db-instances --db-instance-identifier "$1" >/dev/null 2>&1; then
    log "RDS $1 ya existe"; return
  fi
  log "Creando RDS $1 (tarda ~5-10 min)..."
  aws rds create-db-instance --db-instance-identifier "$1" --engine mysql --db-instance-class "$RDS_CLASS" \
    --allocated-storage "$RDS_STORAGE_GB" --storage-type gp2 --master-username admin \
    --master-user-password "$DB_PASSWORD" --db-name "$2" --vpc-security-group-ids "$3" \
    --db-subnet-group-name "$PROJECT-subnets" --no-publicly-accessible --no-multi-az \
    --backup-retention-period 0 --no-deletion-protection \
    --tags "Key=Project,Value=$PROJECT" >/dev/null
}
step_rds_start() {
  aws rds describe-db-subnet-groups --db-subnet-group-name "$PROJECT-subnets" >/dev/null 2>&1 ||
    aws rds create-db-subnet-group --db-subnet-group-name "$PROJECT-subnets" \
      --db-subnet-group-description "MesaTech" --subnet-ids "${SUBNETS[@]}" >/dev/null
  mk_rds rds-catalogo mesatech_catalog "$SG_RDS_CAT"
  mk_rds rds-solicitudes mesatech_orders "$SG_RDS_SOL"
}
step_rds_wait() {
  log "Esperando que ambos RDS estén disponibles..."
  aws rds wait db-instance-available --db-instance-identifier rds-catalogo
  aws rds wait db-instance-available --db-instance-identifier rds-solicitudes
  DB_CAT=$(aws rds describe-db-instances --db-instance-identifier rds-catalogo --query 'DBInstances[0].Endpoint.Address' --output text)
  DB_SOL=$(aws rds describe-db-instances --db-instance-identifier rds-solicitudes --query 'DBInstances[0].Endpoint.Address' --output text)
  log "RDS Catálogo: $DB_CAT | RDS Solicitudes: $DB_SOL"
}

step_brokers() {
  local ud=$UD_DIR id
  { ud_prelude; ud_docker; ud_rabbit_body; ud_end; } |
    render "WAIT_IP=$RABBIT_PUB" "RABBIT_IMAGE=$RABBIT_IMAGE" "RABBIT_ADMIN_PASS=$RABBIT_ADMIN_PASS" \
      "RABBIT_CATALOGO_PASS=$RABBIT_CATALOGO_PASS" "RABBIT_SOLICITUDES_PASS=$RABBIT_SOLICITUDES_PASS" >"$ud/rabbit.sh"
  { ud_prelude; ud_docker; ud_kafka_body; ud_end; } | render "WAIT_IP=$KAFKA_PUB" "KAFKA_TOPICS=$KAFKA_TOPICS" >"$ud/kafka.sh"
  id=$(launch ec2-rabbitmq "$TYPE_RABBIT" "$SG_RABBIT" "$ud/rabbit.sh" 20); st_set ID_RABBIT "$id"; assoc "$id" "$EIP_RABBIT_ALLOC"
  RABBIT_IP=$(priv_ip "$id"); st_set IP_RABBIT "$RABBIT_IP"
  id=$(launch ec2-kafka "$TYPE_KAFKA" "$SG_KAFKA" "$ud/kafka.sh" 30); st_set ID_KAFKA "$id"; assoc "$id" "$EIP_KAFKA_ALLOC"
  KAFKA_IP=$(priv_ip "$id"); st_set IP_KAFKA "$KAFKA_IP"
  log "RabbitMQ $RABBIT_IP | Kafka $KAFKA_IP"
}

step_api() {
  [ -z "${API_ID:-}" ] || { log "API Gateway ya creado ($API_ID)"; return; }
  log "Creando API Gateway MesaTech-API..."
  local cors auth iid m p
  cors=$(printf '{"AllowOrigins":["https://%s","http://localhost:3000"],"AllowMethods":["GET","POST","PUT","DELETE","OPTIONS"],"AllowHeaders":["authorization","content-type"]}' "$REACT_HOST")
  API_ID=$(aws apigatewayv2 create-api --name MesaTech-API --protocol-type HTTP \
    --cors-configuration "$cors" --query ApiId --output text)
  st_set API_ID "$API_ID"
  auth=$(aws apigatewayv2 create-authorizer --api-id "$API_ID" --name MesaTech-EntraID --authorizer-type JWT \
    --identity-source '$request.header.Authorization' \
    --jwt-configuration "{\"Audience\":[\"$API_APP_ID\",\"api://$API_APP_ID\"],\"Issuer\":\"https://login.microsoftonline.com/$TENANT_ID/v2.0\"}" \
    --query AuthorizerId --output text)
  for r in "${ROUTES[@]}"; do
    m=${r%% *}; p=${r#* }
    iid=$(aws apigatewayv2 create-integration --api-id "$API_ID" --integration-type HTTP_PROXY \
      --integration-method "$m" --integration-uri "http://$BFF_IP:8080$p" --payload-format-version 1.0 \
      --query IntegrationId --output text)
    aws apigatewayv2 create-route --api-id "$API_ID" --route-key "$m $p" --target "integrations/$iid" \
      --authorization-type JWT --authorizer-id "$auth" >/dev/null
  done
  aws apigatewayv2 create-stage --api-id "$API_ID" --stage-name "$API_STAGE" --auto-deploy >/dev/null
  log "API: https://$API_ID.execute-api.$REGION.amazonaws.com/$API_STAGE"
}

step_services() {
  local ud=$UD_DIR id envl
  envl="SPRING_DATASOURCE_URL=jdbc:mysql://$DB_CAT:3306/mesatech_catalog?createDatabaseIfNotExist=true
SPRING_DATASOURCE_USERNAME=admin
SPRING_DATASOURCE_PASSWORD=$DB_PASSWORD
SPRING_RABBITMQ_HOST=$RABBIT_IP
SPRING_RABBITMQ_PORT=5672
SPRING_RABBITMQ_USERNAME=usr_catalogo
SPRING_RABBITMQ_PASSWORD=$RABBIT_CATALOGO_PASS
SPRING_RABBITMQ_VIRTUALHOST=mesatech
SPRING_RABBITMQ_VIRTUAL_HOST=mesatech
SPRING_KAFKA_BOOTSTRAP_SERVERS=$KAFKA_IP:9092"
  make_ud_java "$ud/cat.sh" ms-pedidos360-catalog catalogo 8082 400 "$envl" "$CAT_PUB"
  id=$(launch ec2-catalogo "$TYPE_CATALOGO" "$SG_CAT" "$ud/cat.sh" 20); st_set ID_CATALOGO "$id"; assoc "$id" "$EIP_CATALOGO_ALLOC"
  CAT_IP=$(priv_ip "$id"); st_set IP_CATALOGO "$CAT_IP"

  envl="SPRING_DATASOURCE_URL=jdbc:mysql://$DB_SOL:3306/mesatech_orders?createDatabaseIfNotExist=true
SPRING_DATASOURCE_USERNAME=admin
SPRING_DATASOURCE_PASSWORD=$DB_PASSWORD
SPRING_RABBITMQ_HOST=$RABBIT_IP
SPRING_RABBITMQ_PORT=5672
SPRING_RABBITMQ_USERNAME=usr_solicitudes
SPRING_RABBITMQ_PASSWORD=$RABBIT_SOLICITUDES_PASS
SPRING_RABBITMQ_VIRTUALHOST=mesatech
SPRING_RABBITMQ_VIRTUAL_HOST=mesatech
SPRING_KAFKA_BOOTSTRAP_SERVERS=$KAFKA_IP:9092"
  make_ud_java "$ud/sol.sh" ms-pedidos360-orders solicitudes 8081 400 "$envl" "$SOL_PUB"
  id=$(launch ec2-solicitudes "$TYPE_SOLICITUDES" "$SG_SOL" "$ud/sol.sh" 20); st_set ID_SOLICITUDES "$id"; assoc "$id" "$EIP_SOLICITUDES_ALLOC"
  SOL_IP=$(priv_ip "$id"); st_set IP_SOLICITUDES "$SOL_IP"

  envl="URL_MICROSERVICIO_CATALOGO=http://$CAT_IP:8082
URL_MICROSERVICIO_SOLICITUDES=http://$SOL_IP:8081"
  make_ud_java "$ud/bff.sh" bff-mesatech bff 8080 400 "$envl" "$BFF_IP"
  id=$(launch ec2-bff "$TYPE_BFF" "$SG_BFF" "$ud/bff.sh" 20); st_set ID_BFF "$id"
  assoc "$id" "$EIP_BFF_ALLOC"
  log "Catálogo $CAT_IP | Solicitudes $SOL_IP | BFF $BFF_IP"
}

step_react() {
  local ud=$UD_DIR id
  { ud_prelude; ud_react_body; ud_end; } |
    render "WAIT_IP=$REACT_IP" "REPO=$REPO_URL" "BRANCH=$REPO_BRANCH" "REACT_HOST=$REACT_HOST" \
      "API_BASE=https://$API_ID.execute-api.$REGION.amazonaws.com/$API_STAGE" >"$ud/react.sh"
  id=$(launch ec2-react "$TYPE_REACT" "$SG_REACT" "$ud/react.sh" 20); st_set ID_REACT "$id"
  assoc "$id" "$REACT_EIP_ALLOC"
}

summary() {
  cat <<EOF

================ MesaTech Cloud — resumen ================
 React (EC2)   : https://$REACT_HOST
 API Gateway   : https://$API_ID.execute-api.$REGION.amazonaws.com/$API_STAGE
 BFF           : $BFF_IP:8080        Catálogo: $CAT_IP:8082   Solicitudes: $SOL_IP:8081
 RabbitMQ      : $RABBIT_IP (5672)   panel: http://${RABBIT_PUB:-<IP pública>}:15672 (solo tu IP)
 Kafka         : $KAFKA_IP:9092      Kafka UI: http://${KAFKA_PUB:-<IP pública>}:8080 (solo tu IP)
 RDS           : $DB_CAT
                 $DB_SOL
 Claves        : $SECRETS (RDS y RabbitMQ)  |  SSH: ssh -i $KEY_NAME.pem ubuntu@<IP pública>

 PASO MANUAL EN AZURE (si aún no lo hiciste):
   Registros de aplicaciones > MesaTech-Frontend > Autenticación > SPA > agregar URI:
   https://$REACT_HOST     (sin "/" final; conserva http://localhost:3000)

 Las EC2 siguen instalando por ~5-15 min. Revisa con:  ./mesatech-deploy.sh check
==========================================================
EOF
}

# -------------------------------- Comandos -----------------------------------
cmd_up() {
  step_prereq; step_eips; step_network; step_rds_start; step_brokers; step_api
  step_rds_wait; step_services; step_react; summary
}

cmd_status() {
  need_aws; st_load
  aws ec2 describe-instances --filters "Name=tag:Project,Values=$PROJECT" \
    "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].[Tags[?Key==`Name`]|[0].Value,InstanceId,State.Name,InstanceType,PrivateIpAddress,PublicIpAddress]' --output table
  aws rds describe-db-instances --query 'DBInstances[].[DBInstanceIdentifier,DBInstanceStatus,Endpoint.Address]' --output table
  [ -z "${API_ID:-}" ] || echo "API: https://$API_ID.execute-api.$REGION.amazonaws.com/$API_STAGE"
}

cmd_check() {
  need_aws; st_load
  local id name out code v
  for name in RABBIT KAFKA CATALOGO SOLICITUDES BFF REACT; do
    v="ID_$name"; id=${!v:-}; [ -n "$id" ] || { echo "$name: no creada"; continue; }
    out=$(aws ec2 get-console-output --instance-id "$id" --latest --output text 2>/dev/null || true)
    if grep -q MESATECH-READY <<<"$out"; then echo "$name: LISTA"
    elif grep -q MESATECH-FAILED <<<"$out"; then echo "$name: FALLÓ (ssh y revisa /var/log/mesatech-userdata.log)"
    else echo "$name: instalando… (la consola de AWS se actualiza cada pocos minutos)"; fi
  done
  if [ -n "${API_ID:-}" ]; then
    code=$(curl -s -o /dev/null -w '%{http_code}' "https://$API_ID.execute-api.$REGION.amazonaws.com/$API_STAGE/api/v1/categorias" || true)
    echo "API sin token -> HTTP $code (esperado 401)"
  fi
  if [ -n "${EIP_REACT_ALLOC:-${REACT_EIP_ALLOC:-}}" ]; then
    local ip host
    ip=$(aws ec2 describe-addresses --allocation-ids "${REACT_EIP_ALLOC:-$EIP_REACT_ALLOC}" --query 'Addresses[0].PublicIp' --output text)
    code=$(curl -sk -o /dev/null -w '%{http_code}' "https://$ip/" || true)
    host="ec2-${ip//./-}.compute-1.amazonaws.com"
    echo "React https://$host -> HTTP $code (esperado 200)"
  fi
}

cmd_render() { # sin AWS: genera user-data de ejemplo para revisarlos
  mkdir -p rendered
  DB_CAT=db-cat.example; DB_SOL=db-sol.example; RABBIT_IP=10.0.0.1; KAFKA_IP=10.0.0.2; CAT_IP=10.0.0.3; SOL_IP=10.0.0.4
  DB_PASSWORD=EJEMPLO; RABBIT_ADMIN_PASS=EJEMPLO; RABBIT_CATALOGO_PASS=EJEMPLO; RABBIT_SOLICITUDES_PASS=EJEMPLO
  REACT_HOST=ec2-1-2-3-4.compute-1.amazonaws.com; API_ID=abc123
  { ud_prelude; ud_docker; ud_rabbit_body; ud_end; } | render "WAIT_IP=" "RABBIT_IMAGE=$RABBIT_IMAGE" "RABBIT_ADMIN_PASS=x" "RABBIT_CATALOGO_PASS=x" "RABBIT_SOLICITUDES_PASS=x" >rendered/rabbit.sh
  { ud_prelude; ud_docker; ud_kafka_body; ud_end; } | render "WAIT_IP=" "KAFKA_TOPICS=$KAFKA_TOPICS" >rendered/kafka.sh
  make_ud_java rendered/catalogo.sh ms-pedidos360-catalog catalogo 8082 400 "SPRING_DATASOURCE_URL=jdbc:mysql://$DB_CAT:3306/mesatech_catalog?createDatabaseIfNotExist=true"
  make_ud_java rendered/solicitudes.sh ms-pedidos360-orders solicitudes 8081 400 "SPRING_RABBITMQ_HOST=$RABBIT_IP"
  make_ud_java rendered/bff.sh bff-mesatech bff 8080 400 "URL_MICROSERVICIO_CATALOGO=http://$CAT_IP:8082"
  { ud_prelude; ud_react_body; ud_end; } | render "WAIT_IP=1.2.3.4" "REPO=$REPO_URL" "BRANCH=$REPO_BRANCH" "REACT_HOST=$REACT_HOST" "API_BASE=https://$API_ID.execute-api.$REGION.amazonaws.com/$API_STAGE" >rendered/react.sh
  log "User-data de ejemplo en ./rendered (valores de relleno)"
}

cmd_redo_api() {
  need_aws; st_load
  [ -z "${API_ID:-}" ] || aws apigatewayv2 delete-api --api-id "$API_ID"
  st_set API_ID ""; st_load; API_ID=""
  step_eips; step_api
}

cmd_admin_ip() { # nuevo CIDR: reemplaza el acceso de administración en los security groups
  need_aws; st_load
  local new=${1:-} old=${ADMIN_CIDR_CUR:-${ADMIN_CIDR:-}}
  [[ "$new" == */32 || "$new" == 0.0.0.0/0 ]] || die "Uso: $0 admin-ip 1.2.3.4/32   (tu IP: abre https://checkip.amazonaws.com en TU PC; 0.0.0.0/0 = abierto a todos)"
  [ -n "${SG_RABBIT:-}" ] || die "No encuentro los security groups (¿corriste 'up' desde esta misma carpeta?)."
  local pair sg port
  for pair in "$SG_REACT:22" "$SG_BFF:22" "$SG_CAT:22" "$SG_SOL:22" "$SG_RABBIT:22" "$SG_KAFKA:22" \
              "$SG_CAT:8082" "$SG_SOL:8081" "$SG_RABBIT:15672" "$SG_KAFKA:8080"; do
    sg=${pair%%:*}; port=${pair##*:}
    [ -z "$old" ] || [ "$old" = "$new" ] || aws ec2 revoke-security-group-ingress --group-id "$sg" --protocol tcp --port "$port" --cidr "$old" >/dev/null 2>&1 || true
    authorize "$sg" "$port" cidr "$new"
  done
  st_set ADMIN_CIDR_CUR "$new"
  log "Acceso de administración ahora: $new (antes: ${old:-ninguno})"
}

cmd_fix_routes() { # agrega al API existente las rutas que falten (no cambia su URL)
  need_aws; st_load
  [ -n "${API_ID:-}" ] || die "No hay API creado todavía."
  [ -n "${BFF_IP:-}" ] || BFF_IP=$(aws ec2 describe-addresses --allocation-ids "${EIP_BFF_ALLOC:-}" --query 'Addresses[0].PublicIp' --output text)
  local auth have r m p iid n=0
  auth=$(aws apigatewayv2 get-authorizers --api-id "$API_ID" --query 'Items[0].AuthorizerId' --output text)
  have=$(aws apigatewayv2 get-routes --api-id "$API_ID" --query 'Items[].RouteKey' --output text)
  for r in "${ROUTES[@]}"; do
    grep -qxF -- "$r" <<<"$(tr '\t' '\n' <<<"$have")" && continue
    m=${r%% *}; p=${r#* }
    iid=$(aws apigatewayv2 create-integration --api-id "$API_ID" --integration-type HTTP_PROXY \
      --integration-method "$m" --integration-uri "http://$BFF_IP:8080$p" --payload-format-version 1.0 \
      --query IntegrationId --output text)
    aws apigatewayv2 create-route --api-id "$API_ID" --route-key "$r" --target "integrations/$iid" \
      --authorization-type JWT --authorizer-id "$auth" >/dev/null
    log "Ruta agregada: $r"; n=$((n+1))
  done
  log "Listo: $n ruta(s) nueva(s); el API tiene ahora ${#ROUTES[@]} rutas."
}

cmd_destroy() {
  need_aws; st_load
  warn "Esto borra EC2, RDS, API Gateway, security groups y las Elastic IP (menos la de React). Se conserva la Elastic IP de React."
  read -r -p "Escribe 'borrar' para continuar: " ans; [ "$ans" = borrar ] || die "Cancelado."
  local ids
  ids=$(aws ec2 describe-instances --filters "Name=tag:Project,Values=$PROJECT" \
    "Name=instance-state-name,Values=pending,running,stopping,stopped" --query 'Reservations[].Instances[].InstanceId' --output text)
  if [ -n "$ids" ]; then
    # shellcheck disable=SC2086
    aws ec2 terminate-instances --instance-ids $ids >/dev/null
    # shellcheck disable=SC2086
    aws ec2 wait instance-terminated --instance-ids $ids
  fi
  for d in rds-catalogo rds-solicitudes; do
    aws rds delete-db-instance --db-instance-identifier "$d" --skip-final-snapshot --delete-automated-backups >/dev/null 2>&1 || true
  done
  for d in rds-catalogo rds-solicitudes; do
    aws rds wait db-instance-deleted --db-instance-identifier "$d" 2>/dev/null || true
  done
  aws rds delete-db-subnet-group --db-subnet-group-name "$PROJECT-subnets" 2>/dev/null || true
  [ -z "${API_ID:-}" ] || aws apigatewayv2 delete-api --api-id "$API_ID" 2>/dev/null || true
  for v in EIP_BFF_ALLOC EIP_RABBIT_ALLOC EIP_KAFKA_ALLOC EIP_CATALOGO_ALLOC EIP_SOLICITUDES_ALLOC; do
    [ -z "${!v:-}" ] || aws ec2 release-address --allocation-id "${!v}" 2>/dev/null || true
  done
  for v in SG_RDS_CAT SG_RDS_SOL SG_REACT SG_BFF SG_CAT SG_SOL SG_RABBIT SG_KAFKA; do
    [ -z "${!v:-}" ] || aws ec2 delete-security-group --group-id "${!v}" 2>/dev/null || warn "No pude borrar ${!v} (reintenta en 1 min)"
  done
  rm -f "$STATE"
  log "Listo. Se conservó la Elastic IP de React."
}

main() {
  case "${1:-}" in
    up) cmd_up ;;
    status) cmd_status ;;
    check) cmd_check ;;
    render) cmd_render ;;
    redo-api) cmd_redo_api ;;
    admin-ip) cmd_admin_ip "${2:-}" ;;
    fix-routes) cmd_fix_routes ;;
    destroy) cmd_destroy ;;
    *) sed -n '2,19p' "$0"; exit 1 ;;
  esac
}
main "$@"
