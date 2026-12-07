#!/bin/bash

# Tarea 2_13 - Limpieza de todos los recursos etiquetados con Tarea=2_13
# Jorge Escrich Laorden
#
# Uso: ./cleanup-2_13.sh
# Borra instancias, NAT Gateway, IGW, tablas de rutas, subredes y security
# groups de la VPC creada por vpcSubnetEc2-2_13.sh (y por el script Python).

set -uo pipefail

REGION="us-east-1"
FILTRO_TAREA="Name=tag:Tarea,Values=2_13"

VPC_ID=$(aws ec2 describe-vpcs --region "$REGION" \
  --filters "$FILTRO_TAREA" \
  --query "Vpcs[0].VpcId" --output text)

if [ -z "$VPC_ID" ] || [ "$VPC_ID" = "None" ]; then
  echo "No hay ninguna VPC con la etiqueta Tarea=2_13. Nada que borrar."
  exit 0
fi

echo "=== Limpiando VPC $VPC_ID ==="

echo "--- 1. Terminando instancias ---"
IDS=$(aws ec2 describe-instances --region "$REGION" \
  --filters "$FILTRO_TAREA" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query "Reservations[].Instances[].InstanceId" --output text)
if [ -n "$IDS" ]; then
  aws ec2 terminate-instances --region "$REGION" --instance-ids $IDS >/dev/null
  aws ec2 wait instance-terminated --region "$REGION" --instance-ids $IDS
  echo "Instancias terminadas: $IDS"
else
  echo "Sin instancias."
fi

echo "--- 2. Borrando NAT Gateways ---"
NATS=$(aws ec2 describe-nat-gateways --region "$REGION" \
  --filter "$FILTRO_TAREA" "Name=state,Values=pending,available" \
  --query "NatGateways[].NatGatewayId" --output text)
for nat in $NATS; do
  aws ec2 delete-nat-gateway --region "$REGION" --nat-gateway-id "$nat" >/dev/null
  echo "NAT Gateway $nat en borrado..."
done
for nat in $NATS; do
  aws ec2 wait nat-gateway-deleted --region "$REGION" --nat-gateway-ids "$nat"
  echo "NAT Gateway $nat borrado."
done

echo "--- 3. Borrando tablas de rutas no principales ---"
RTS=$(aws ec2 describe-route-tables --region "$REGION" \
  --filters "$FILTRO_TAREA" \
  --query "RouteTables[].RouteTableId" --output text)
for rt in $RTS; do
  ASOC=$(aws ec2 describe-route-tables --region "$REGION" --route-table-ids "$rt" \
    --query "RouteTables[0].Associations[?Main==\`false\`].RouteTableAssociationId" --output text)
  for asoc in $ASOC; do
    aws ec2 disassociate-route-table --region "$REGION" --association-id "$asoc" >/dev/null
  done
  aws ec2 delete-route-table --region "$REGION" --route-table-id "$rt" >/dev/null
  echo "Tabla de rutas $rt borrada."
done

echo "--- 4. Borrando Internet Gateway ---"
IGWS=$(aws ec2 describe-internet-gateways --region "$REGION" \
  --filters "$FILTRO_TAREA" \
  --query "InternetGateways[].InternetGatewayId" --output text)
for igw in $IGWS; do
  aws ec2 detach-internet-gateway --region "$REGION" --internet-gateway-id "$igw" --vpc-id "$VPC_ID" >/dev/null 2>&1
  aws ec2 delete-internet-gateway --region "$REGION" --internet-gateway-id "$igw" >/dev/null
  echo "IGW $igw borrado."
done

echo "--- 5. Borrando subredes ---"
SUBNETS=$(aws ec2 describe-subnets --region "$REGION" \
  --filters "$FILTRO_TAREA" \
  --query "Subnets[].SubnetId" --output text)
for sub in $SUBNETS; do
  aws ec2 delete-subnet --region "$REGION" --subnet-id "$sub" >/dev/null
  echo "Subred $sub borrada."
done

echo "--- 6. Borrando security groups ---"
SGS=$(aws ec2 describe-security-groups --region "$REGION" \
  --filters "$FILTRO_TAREA" \
  --query "SecurityGroups[].GroupId" --output text)
for sg in $SGS; do
  aws ec2 delete-security-group --region "$REGION" --group-id "$sg" >/dev/null
  echo "SG $sg borrado."
done

echo "--- 7. Borrando VPC ---"
aws ec2 delete-vpc --region "$REGION" --vpc-id "$VPC_ID"
echo "VPC $VPC_ID borrada."
echo "=== Limpieza completada ==="
