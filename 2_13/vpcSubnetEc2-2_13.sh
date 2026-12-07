#!/bin/bash

# Tarea 2_13 - NAT Gateway regional (Salida a Internet multi-AZ)
# Jorge Escrich Laorden

set -euo pipefail

REGION="us-east-1"
AZ_A="us-east-1a"
AZ_B="us-east-1b"

# Direccionamiento de red
VPC_CIDR="172.16.0.0/16"
PUBLIC_SUBNET_A_CIDR="172.16.0.0/20"
PUBLIC_SUBNET_B_CIDR="172.16.16.0/20"
PRIVATE_SUBNET_A_CIDR="172.16.64.0/20"
PRIVATE_SUBNET_B_CIDR="172.16.80.0/20"

# IPs privadas fijas de las instancias
BASTION_IP="172.16.0.100"
PRIV_A_IP="172.16.64.100"
PRIV_B_IP="172.16.80.100"

# Parámetros EC2
AMI_ID="ami-0b6d9d3d33ba97d99"
INSTANCE_TYPE="t3.micro"
KEY_NAME="vockey"
# La AMI usada es Ubuntu (Canonical), por lo que el usuario SSH es "ubuntu".
# (si se cambiara a Amazon Linux 2023/2025, aquí iría "ec2-user")
SSH_USER="ubuntu"

echo "=== 1. Creando VPC ($VPC_CIDR) en $REGION ==="
VPC_ID=$(aws ec2 create-vpc \
  --region "$REGION" \
  --cidr-block "$VPC_CIDR" \
  --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=natreg-2_13-vpc},{Key=Tarea,Value=2_13}]" \
  --query "Vpc.VpcId" \
  --output text)

aws ec2 modify-vpc-attribute --region "$REGION" --vpc-id "$VPC_ID" --enable-dns-support '{"Value":true}'
aws ec2 modify-vpc-attribute --region "$REGION" --vpc-id "$VPC_ID" --enable-dns-hostnames '{"Value":true}'
echo "VPC: $VPC_ID"

echo "=== 2. Creando subredes públicas y privadas (AZ a y AZ b) ==="
SUB_PUB_A=$(aws ec2 create-subnet \
  --region "$REGION" \
  --vpc-id "$VPC_ID" \
  --cidr-block "$PUBLIC_SUBNET_A_CIDR" \
  --availability-zone "$AZ_A" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=public1-2_13-us-east-1a},{Key=Tarea,Value=2_13}]" \
  --query "Subnet.SubnetId" \
  --output text)

SUB_PUB_B=$(aws ec2 create-subnet \
  --region "$REGION" \
  --vpc-id "$VPC_ID" \
  --cidr-block "$PUBLIC_SUBNET_B_CIDR" \
  --availability-zone "$AZ_B" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=public2-2_13-us-east-1b},{Key=Tarea,Value=2_13}]" \
  --query "Subnet.SubnetId" \
  --output text)

SUB_PRIV_A=$(aws ec2 create-subnet \
  --region "$REGION" \
  --vpc-id "$VPC_ID" \
  --cidr-block "$PRIVATE_SUBNET_A_CIDR" \
  --availability-zone "$AZ_A" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=private1-2_13-us-east-1a},{Key=Tarea,Value=2_13}]" \
  --query "Subnet.SubnetId" \
  --output text)

SUB_PRIV_B=$(aws ec2 create-subnet \
  --region "$REGION" \
  --vpc-id "$VPC_ID" \
  --cidr-block "$PRIVATE_SUBNET_B_CIDR" \
  --availability-zone "$AZ_B" \
  --tag-specifications "ResourceType=subnet,Tags=[{Key=Name,Value=private2-2_13-us-east-1b},{Key=Tarea,Value=2_13}]" \
  --query "Subnet.SubnetId" \
  --output text)

echo "Subred pública A:  $SUB_PUB_A ($PUBLIC_SUBNET_A_CIDR, $AZ_A)"
echo "Subred pública B:  $SUB_PUB_B ($PUBLIC_SUBNET_B_CIDR, $AZ_B)"
echo "Subred privada A:  $SUB_PRIV_A ($PRIVATE_SUBNET_A_CIDR, $AZ_A)"
echo "Subred privada B:  $SUB_PRIV_B ($PRIVATE_SUBNET_B_CIDR, $AZ_B)"

echo "=== 3. Creando Internet Gateway y tabla de rutas pública ==="
IGW_ID=$(aws ec2 create-internet-gateway \
  --region "$REGION" \
  --tag-specifications "ResourceType=internet-gateway,Tags=[{Key=Name,Value=natreg-2_13-igw},{Key=Tarea,Value=2_13}]" \
  --query "InternetGateway.InternetGatewayId" \
  --output text)

aws ec2 attach-internet-gateway --region "$REGION" --internet-gateway-id "$IGW_ID" --vpc-id "$VPC_ID"

RT_PUBLIC_ID=$(aws ec2 create-route-table \
  --region "$REGION" \
  --vpc-id "$VPC_ID" \
  --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=natreg-2_13-rtb-public},{Key=Tarea,Value=2_13}]" \
  --query "RouteTable.RouteTableId" \
  --output text)

aws ec2 create-route --region "$REGION" --route-table-id "$RT_PUBLIC_ID" --destination-cidr-block "0.0.0.0/0" --gateway-id "$IGW_ID" >/dev/null
aws ec2 associate-route-table --region "$REGION" --route-table-id "$RT_PUBLIC_ID" --subnet-id "$SUB_PUB_A" >/dev/null
aws ec2 associate-route-table --region "$REGION" --route-table-id "$RT_PUBLIC_ID" --subnet-id "$SUB_PUB_B" >/dev/null
echo "IGW: $IGW_ID | Tabla pública: $RT_PUBLIC_ID"

echo "=== 4. Creando NAT Gateway REGIONAL (modo automático, sin subred ni EIP) ==="
NAT_ID=$(aws ec2 create-nat-gateway \
  --region "$REGION" \
  --vpc-id "$VPC_ID" \
  --availability-mode regional \
  --tag-specifications "ResourceType=natgateway,Tags=[{Key=Name,Value=nat-regional-2_13},{Key=Tarea,Value=2_13}]" \
  --query "NatGateway.NatGatewayId" \
  --output text)

echo "NAT Gateway regional creado: $NAT_ID"
echo "Esperando a que el NAT Gateway esté disponible..."
aws ec2 wait nat-gateway-available --region "$REGION" --nat-gateway-ids "$NAT_ID"
echo "NAT Gateway disponible: $NAT_ID"

echo "=== 5. Creando tabla de rutas privada compartida hacia el NAT regional ==="
RT_PRIVATE_ID=$(aws ec2 create-route-table \
  --region "$REGION" \
  --vpc-id "$VPC_ID" \
  --tag-specifications "ResourceType=route-table,Tags=[{Key=Name,Value=natreg-2_13-rtb-privada},{Key=Tarea,Value=2_13}]" \
  --query "RouteTable.RouteTableId" \
  --output text)

aws ec2 create-route --region "$REGION" --route-table-id "$RT_PRIVATE_ID" --destination-cidr-block "0.0.0.0/0" --nat-gateway-id "$NAT_ID" >/dev/null
aws ec2 associate-route-table --region "$REGION" --route-table-id "$RT_PRIVATE_ID" --subnet-id "$SUB_PRIV_A" >/dev/null
aws ec2 associate-route-table --region "$REGION" --route-table-id "$RT_PRIVATE_ID" --subnet-id "$SUB_PRIV_B" >/dev/null
echo "Tabla privada compartida: $RT_PRIVATE_ID -> $NAT_ID"

echo "=== 6. Creando Security Groups (bastion y privadas) ==="
# OJO: AWS reserva el prefijo "sg-" para los IDs de security group,
# por lo que el GroupName NO puede empezar por "sg-" (solo el tag Name puede).
SG_BASTION_ID=$(aws ec2 create-security-group \
  --region "$REGION" \
  --group-name "bastion-sg-2_13" \
  --description "SSH desde Internet hacia bastion (Tarea 2_13)" \
  --vpc-id "$VPC_ID" \
  --tag-specifications "ResourceType=security-group,Tags=[{Key=Name,Value=bastion-sg-2_13},{Key=Tarea,Value=2_13}]" \
  --query "GroupId" \
  --output text)

aws ec2 authorize-security-group-ingress \
  --region "$REGION" \
  --group-id "$SG_BASTION_ID" \
  --protocol tcp \
  --port 22 \
  --cidr "0.0.0.0/0" >/dev/null

SG_PRIV_ID=$(aws ec2 create-security-group \
  --region "$REGION" \
  --group-name "privadas-sg-2_13" \
  --description "SSH e ICMP desde bastion-sg hacia instancias privadas (Tarea 2_13)" \
  --vpc-id "$VPC_ID" \
  --tag-specifications "ResourceType=security-group,Tags=[{Key=Name,Value=privadas-sg-2_13},{Key=Tarea,Value=2_13}]" \
  --query "GroupId" \
  --output text)

aws ec2 authorize-security-group-ingress \
  --region "$REGION" \
  --group-id "$SG_PRIV_ID" \
  --ip-permissions "[
    {\"IpProtocol\":\"tcp\",\"FromPort\":22,\"ToPort\":22,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_BASTION_ID\"}]},
    {\"IpProtocol\":\"icmp\",\"FromPort\":-1,\"ToPort\":-1,\"UserIdGroupPairs\":[{\"GroupId\":\"$SG_BASTION_ID\"}]}
  ]" >/dev/null

echo "SG Bastion:   $SG_BASTION_ID"
echo "SG Privadas:  $SG_PRIV_ID"

echo "=== 7. Lanzando instancias EC2 (bastion, privada-A, privada-B) ==="
EC2_BASTION_ID=$(aws ec2 run-instances \
  --region "$REGION" \
  --image-id "$AMI_ID" \
  --count 1 \
  --instance-type "$INSTANCE_TYPE" \
  --key-name "$KEY_NAME" \
  --network-interfaces "[{
    \"DeviceIndex\":0,
    \"SubnetId\":\"$SUB_PUB_A\",
    \"PrivateIpAddress\":\"$BASTION_IP\",
    \"Groups\":[\"$SG_BASTION_ID\"],
    \"AssociatePublicIpAddress\":true
  }]" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=bastion-2_13},{Key=Tarea,Value=2_13}]" \
  --query "Instances[0].InstanceId" \
  --output text)

EC2_PRIV_A_ID=$(aws ec2 run-instances \
  --region "$REGION" \
  --image-id "$AMI_ID" \
  --count 1 \
  --instance-type "$INSTANCE_TYPE" \
  --key-name "$KEY_NAME" \
  --subnet-id "$SUB_PRIV_A" \
  --private-ip-address "$PRIV_A_IP" \
  --security-group-ids "$SG_PRIV_ID" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=privada-A-2_13},{Key=Tarea,Value=2_13}]" \
  --query "Instances[0].InstanceId" \
  --output text)

EC2_PRIV_B_ID=$(aws ec2 run-instances \
  --region "$REGION" \
  --image-id "$AMI_ID" \
  --count 1 \
  --instance-type "$INSTANCE_TYPE" \
  --key-name "$KEY_NAME" \
  --subnet-id "$SUB_PRIV_B" \
  --private-ip-address "$PRIV_B_IP" \
  --security-group-ids "$SG_PRIV_ID" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=privada-B-2_13},{Key=Tarea,Value=2_13}]" \
  --query "Instances[0].InstanceId" \
  --output text)

echo "Esperando a que las instancias estén en estado running..."
aws ec2 wait instance-running --region "$REGION" --instance-ids "$EC2_BASTION_ID" "$EC2_PRIV_A_ID" "$EC2_PRIV_B_ID"

BASTION_PUBLIC_IP=$(aws ec2 describe-instances \
  --region "$REGION" \
  --instance-ids "$EC2_BASTION_ID" \
  --query "Reservations[0].Instances[0].PublicIpAddress" \
  --output text)

echo ""
echo "================ RESUMEN TAREA 2_13 ================"
echo "VPC:              $VPC_ID ($VPC_CIDR)"
echo "Subred pública A: $SUB_PUB_A ($PUBLIC_SUBNET_A_CIDR, $AZ_A)"
echo "Subred pública B: $SUB_PUB_B ($PUBLIC_SUBNET_B_CIDR, $AZ_B)"
echo "Subred privada A: $SUB_PRIV_A ($PRIVATE_SUBNET_A_CIDR, $AZ_A)"
echo "Subred privada B: $SUB_PRIV_B ($PRIVATE_SUBNET_B_CIDR, $AZ_B)"
echo "IGW:              $IGW_ID (RT pública: $RT_PUBLIC_ID)"
echo "NAT Regional:     $NAT_ID (modo regional automático)"
echo "RT Privada común: $RT_PRIVATE_ID (0.0.0.0/0 -> $NAT_ID)"
echo "Bastion:          $EC2_BASTION_ID (privada $BASTION_IP / pública $BASTION_PUBLIC_IP)"
echo "Privada A:        $EC2_PRIV_A_ID (privada $PRIV_A_IP, $AZ_A, sin IP pública)"
echo "Privada B:        $EC2_PRIV_B_ID (privada $PRIV_B_IP, $AZ_B, sin IP pública)"
echo "===================================================="