import boto3

# Tarea 2_13 - NAT Gateway regional (Salida a Internet multi-AZ)
# Jorge Escrich Laorden

REGION = "us-east-1"
AZ_A = "us-east-1a"
AZ_B = "us-east-1b"

# Direccionamiento de red
VPC_CIDR = "172.16.0.0/16"
PUBLIC_SUBNET_A_CIDR = "172.16.0.0/20"
PUBLIC_SUBNET_B_CIDR = "172.16.16.0/20"
PRIVATE_SUBNET_A_CIDR = "172.16.64.0/20"
PRIVATE_SUBNET_B_CIDR = "172.16.80.0/20"

# IPs privadas fijas de las instancias
BASTION_IP = "172.16.0.100"
PRIV_A_IP = "172.16.64.100"
PRIV_B_IP = "172.16.80.100"

# Parámetros EC2
AMI_ID = "ami-0b6d9d3d33ba97d99"
INSTANCE_TYPE = "t3.micro"
KEY_NAME = "vockey"

TAGS_TAREA = [{"Key": "Tarea", "Value": "2_13"}]


def etiquetar(ec2, resource_id: str, nombre: str) -> None:
    ec2.create_tags(
        Resources=[resource_id],
        Tags=[{"Key": "Name", "Value": nombre}] + TAGS_TAREA,
    )


def crear_vpc(ec2) -> str:
    vpc = ec2.create_vpc(CidrBlock=VPC_CIDR)
    vpc_id = vpc["Vpc"]["VpcId"]
    ec2.modify_vpc_attribute(VpcId=vpc_id, EnableDnsSupport={"Value": True})
    ec2.modify_vpc_attribute(VpcId=vpc_id, EnableDnsHostnames={"Value": True})
    etiquetar(ec2, vpc_id, "natreg-2_13-vpc")
    print(f"✅ VPC creada: {vpc_id} ({VPC_CIDR})")
    return vpc_id


def crear_subnet(ec2, vpc_id: str, cidr_block: str, az: str, nombre: str) -> str:
    subnet = ec2.create_subnet(
        VpcId=vpc_id,
        CidrBlock=cidr_block,
        AvailabilityZone=az,
    )
    subnet_id = subnet["Subnet"]["SubnetId"]
    etiquetar(ec2, subnet_id, nombre)
    print(f"✅ Subred {nombre} creada: {subnet_id} ({cidr_block}, {az})")
    return subnet_id


def crear_igw_y_rt_publica(ec2, vpc_id: str, public_subnet_ids: list[str]) -> tuple[str, str]:
    igw = ec2.create_internet_gateway()
    igw_id = igw["InternetGateway"]["InternetGatewayId"]
    ec2.attach_internet_gateway(InternetGatewayId=igw_id, VpcId=vpc_id)
    etiquetar(ec2, igw_id, "natreg-2_13-igw")

    rt = ec2.create_route_table(VpcId=vpc_id)
    rt_id = rt["RouteTable"]["RouteTableId"]
    ec2.create_route(
        RouteTableId=rt_id,
        DestinationCidrBlock="0.0.0.0/0",
        GatewayId=igw_id,
    )
    for subnet_id in public_subnet_ids:
        ec2.associate_route_table(RouteTableId=rt_id, SubnetId=subnet_id)

    etiquetar(ec2, rt_id, "natreg-2_13-rtb-public")
    print(f"✅ IGW {igw_id} y tabla pública {rt_id} creados y asociados.")
    return igw_id, rt_id


def crear_nat_regional(ec2, vpc_id: str) -> str:
    """Crea un NAT Gateway regional en modo automático (sin subred ni EIP)."""
    resp = ec2.create_nat_gateway(
        VpcId=vpc_id,
        AvailabilityMode="regional",
        TagSpecifications=[
            {
                "ResourceType": "natgateway",
                "Tags": [{"Key": "Name", "Value": "nat-regional-2_13"}] + TAGS_TAREA,
            }
        ],
    )
    nat_id = resp["NatGateway"]["NatGatewayId"]
    print(f"✅ NAT Gateway regional creado: {nat_id}")
    print("⏳ Esperando a que el NAT Gateway esté disponible...")
    ec2.get_waiter("nat_gateway_available").wait(NatGatewayIds=[nat_id])
    print("✅ NAT Gateway regional disponible.")
    return nat_id


def crear_rt_privada_compartida(ec2, vpc_id: str, nat_id: str, private_subnet_ids: list[str]) -> str:
    """Crea una única tabla privada con 0.0.0.0/0 -> NAT regional y la asocia a todas las privadas."""
    rt = ec2.create_route_table(VpcId=vpc_id)
    rt_id = rt["RouteTable"]["RouteTableId"]
    ec2.create_route(
        RouteTableId=rt_id,
        DestinationCidrBlock="0.0.0.0/0",
        NatGatewayId=nat_id,
    )
    for subnet_id in private_subnet_ids:
        ec2.associate_route_table(RouteTableId=rt_id, SubnetId=subnet_id)

    etiquetar(ec2, rt_id, "natreg-2_13-rtb-privada")
    print(f"✅ Tabla privada compartida {rt_id} -> {nat_id} asociada a {len(private_subnet_ids)} subredes.")
    return rt_id


def crear_security_groups(ec2, vpc_id: str) -> tuple[str, str]:
    sg_bastion = ec2.create_security_group(
        GroupName="sg-bastion-2_13",
        Description="SSH desde Internet hacia bastion (Tarea 2_13)",
        VpcId=vpc_id,
    )
    sg_bastion_id = sg_bastion["GroupId"]
    etiquetar(ec2, sg_bastion_id, "sg-bastion-2_13")

    ec2.authorize_security_group_ingress(
        GroupId=sg_bastion_id,
        IpPermissions=[
            {
                "IpProtocol": "tcp",
                "FromPort": 22,
                "ToPort": 22,
                "IpRanges": [{"CidrIp": "0.0.0.0/0"}],
            }
        ],
    )

    sg_priv = ec2.create_security_group(
        GroupName="sg-privadas-2_13",
        Description="SSH e ICMP desde sg-bastion hacia instancias privadas (Tarea 2_13)",
        VpcId=vpc_id,
    )
    sg_priv_id = sg_priv["GroupId"]
    etiquetar(ec2, sg_priv_id, "sg-privadas-2_13")

    ec2.authorize_security_group_ingress(
        GroupId=sg_priv_id,
        IpPermissions=[
            {
                "IpProtocol": "tcp",
                "FromPort": 22,
                "ToPort": 22,
                "UserIdGroupPairs": [{"GroupId": sg_bastion_id}],
            },
            {
                "IpProtocol": "icmp",
                "FromPort": -1,
                "ToPort": -1,
                "UserIdGroupPairs": [{"GroupId": sg_bastion_id}],
            },
        ],
    )

    print(f"✅ Security Groups creados: bastion={sg_bastion_id}, privadas={sg_priv_id}")
    return sg_bastion_id, sg_priv_id


def crear_ec2(
    ec2,
    subnet_id: str,
    sg_id: str,
    private_ip: str,
    nombre: str,
    ip_publica: bool = False,
) -> str:
    params = {
        "ImageId": AMI_ID,
        "InstanceType": INSTANCE_TYPE,
        "MinCount": 1,
        "MaxCount": 1,
        "KeyName": KEY_NAME,
        "NetworkInterfaces": [
            {
                "DeviceIndex": 0,
                "SubnetId": subnet_id,
                "PrivateIpAddress": private_ip,
                "Groups": [sg_id],
                "AssociatePublicIpAddress": ip_publica,
            }
        ],
    }
    resp = ec2.run_instances(**params)
    instance_id = resp["Instances"][0]["InstanceId"]
    etiquetar(ec2, instance_id, nombre)
    print(f"✅ Instancia {nombre} creada: {instance_id} (IP privada {private_ip})")
    return instance_id


if __name__ == "__main__":
    ec2 = boto3.client("ec2", region_name=REGION)

    vpc_id = crear_vpc(ec2)

    sub_pub_a = crear_subnet(ec2, vpc_id, PUBLIC_SUBNET_A_CIDR, AZ_A, "public1-2_13-us-east-1a")
    sub_pub_b = crear_subnet(ec2, vpc_id, PUBLIC_SUBNET_B_CIDR, AZ_B, "public2-2_13-us-east-1b")
    sub_priv_a = crear_subnet(ec2, vpc_id, PRIVATE_SUBNET_A_CIDR, AZ_A, "private1-2_13-us-east-1a")
    sub_priv_b = crear_subnet(ec2, vpc_id, PRIVATE_SUBNET_B_CIDR, AZ_B, "private2-2_13-us-east-1b")

    igw_id, rt_public_id = crear_igw_y_rt_publica(ec2, vpc_id, [sub_pub_a, sub_pub_b])

    nat_id = crear_nat_regional(ec2, vpc_id)
    rt_private_id = crear_rt_privada_compartida(ec2, vpc_id, nat_id, [sub_priv_a, sub_priv_b])

    sg_bastion_id, sg_priv_id = crear_security_groups(ec2, vpc_id)

    bastion_id = crear_ec2(ec2, sub_pub_a, sg_bastion_id, BASTION_IP, "bastion-2_13", ip_publica=True)
    priv_a_id = crear_ec2(ec2, sub_priv_a, sg_priv_id, PRIV_A_IP, "privada-A-2_13", ip_publica=False)
    priv_b_id = crear_ec2(ec2, sub_priv_b, sg_priv_id, PRIV_B_IP, "privada-B-2_13", ip_publica=False)

    print("⏳ Esperando a que las instancias estén en estado running...")
    ec2.get_waiter("instance_running").wait(InstanceIds=[bastion_id, priv_a_id, priv_b_id])

    bastion_pub_ip = (
        ec2.describe_instances(InstanceIds=[bastion_id])["Reservations"][0]["Instances"][0].get("PublicIpAddress", "N/A")
    )

    print("\n================ RESUMEN TAREA 2_13 ================")
    print(f"VPC:              {vpc_id} ({VPC_CIDR})")
    print(f"Subred pública A: {sub_pub_a} ({PUBLIC_SUBNET_A_CIDR}, {AZ_A})")
    print(f"Subred pública B: {sub_pub_b} ({PUBLIC_SUBNET_B_CIDR}, {AZ_B})")
    print(f"Subred privada A: {sub_priv_a} ({PRIVATE_SUBNET_A_CIDR}, {AZ_A})")
    print(f"Subred privada B: {sub_priv_b} ({PRIVATE_SUBNET_B_CIDR}, {AZ_B})")
    print(f"IGW:              {igw_id} (RT pública: {rt_public_id})")
    print(f"NAT Regional:     {nat_id} (modo regional automático)")
    print(f"RT Privada común: {rt_private_id} (0.0.0.0/0 -> {nat_id})")
    print(f"Bastion:          {bastion_id} (privada {BASTION_IP} / pública {bastion_pub_ip})")
    print(f"Privada A:        {priv_a_id} (privada {PRIV_A_IP}, {AZ_A}, sin IP pública)")
    print(f"Privada B:        {priv_b_id} (privada {PRIV_B_IP}, {AZ_B}, sin IP pública)")
    print("\nSalto SSH desde tu equipo:")
    print(f"  ssh -J ec2-user@{bastion_pub_ip} ec2-user@{PRIV_A_IP}")
    print(f"  ssh -J ec2-user@{bastion_pub_ip} ec2-user@{PRIV_B_IP}")
    print("====================================================")