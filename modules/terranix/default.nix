{ config, lib, ... }:
let
  # Credit: https://github.com/input-output-hk/cardano-monitoring/blob/065c923c1fb54f8bb6056ded67c4273a7f58c8d9/flake/opentofu/cluster.nix#L32-L39
  mkSecurityGroupRule = lib.recursiveUpdate {
    protocol = "tcp";
    cidr_blocks = [ "0.0.0.0/0" ];
    ipv6_cidr_blocks = [ "::/0" ];
    prefix_list_ids = [ ];
    security_groups = [ ];
    self = true;
  };
in
{

  provider.aws.region = "ap-south-1";

  backend.s3 = {
    bucket = "chutney-tf-state-1";
    key = "terraform.tfstate";
    region = config.provider.aws.region;
  };

  resource.aws_vpc.chutney.cidr_block = "10.0.0.0/16";
  resource.aws_internet_gateway.chutney.vpc_id = "\${aws_vpc.chutney.id}";
  resource.aws_route_table.chutney.vpc_id = "\${aws_vpc.chutney.id}";
  resource.aws_route.ipv4 = {
    route_table_id = "\${aws_route_table.chutney.id}";
    destination_cidr_block = "0.0.0.0/0";
    gateway_id = "\${aws_internet_gateway.chutney.id}";
  };
  resource.aws_subnet.chutney = {
    vpc_id = "\${aws_vpc.chutney.id}";
    cidr_block = "10.0.1.0/24";
  };
  resource.aws_route_table_association.chutney_route = {
    subnet_id = "\${aws_subnet.chutney.id}";
    route_table_id = "\${aws_route_table.chutney.id}";
  };
  resource.aws_security_group.allow_web_and_ssh = {
    vpc_id = "\${aws_vpc.chutney.id}";
    ingress = map mkSecurityGroupRule [
      {
        description = "Allow HTTPS";
        from_port = 443;
        to_port = 443;
        cidr_blocks = [
          # Office account NAT IPs
          "3.108.29.20/32"
          "3.6.229.76/32"
          "3.108.38.222/32"
          # VPN IPs
          "3.7.40.245/32"
          "13.232.74.226/32"
          "65.1.52.128/32"
          # Data team
          "3.6.240.10/32"
          "3.6.76.130/32"
          "13.127.37.230/32"
          "51.24.73.15/32"
          "18.132.44.226/32"
          "51.200.0.227/32"
          "13.235.85.36/32"
          "3.7.117.16/32"
          # cards pg
          "43.204.183.104/32"
          "43.205.10.152/32"
          "43.204.247.234/32"
          # hypercredit 
          "43.204.91.10/32"
          # jusbiz
          "13.203.55.34/32"
          "13.202.212.115/32"
        ];
        ipv6_cidr_blocks = [ ]; # Override the inherited public IPv6 access.
      }
      {
        description = "Allow SSH";
        from_port = 22;
        to_port = 22;
        cidr_blocks = [
          "3.7.40.245/32"
          "13.232.74.226/32"
          "65.1.52.128/32"
        ];
        ipv6_cidr_blocks = [ ]; # Override the inherited public IPv6 access.
      }
    ];

    egress = map mkSecurityGroupRule [
      {
        description = "Allow outbound traffic";
        from_port = 0;
        to_port = 0;
        protocol = "-1";
      }
    ];
  };

  resource.aws_key_pair.deployer = {
    key_name = "deployer-pub-key";
    public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFN5Ov2zDIG59/DaYKjT0sMWIY15er1DZCT9SIak07vK";
  };

  # Create VPS (EC2 instance)
  resource.aws_instance.chutney = {
    # AMI ID obtained from https://nixos.github.io/amis/
    # In <https://nixos.github.io/amis/> use the command in "AWS CLI" section to filter for AMIs with Name: `inputs.self.nixosConfigurations.chutney.config.system.nixos.release`, Region: `config.provider.aws.region` and Architecture: `arm64`. You can also use the 'AMI table" in the same page.
    ami = "ami-0de609c5438cf96ac";
    instance_type = "t4g.large";
    vpc_security_group_ids = [ "\${aws_security_group.allow_web_and_ssh.id}" ];
    subnet_id = "\${aws_subnet.chutney.id}";
    key_name = config.resource.aws_key_pair.deployer.key_name;
    iam_instance_profile = "\${aws_iam_instance_profile.chutney_profile.id}";
    root_block_device = {
      volume_size = 100; # In GB
      volume_type = "gp3";
      iops = 3000;
    };
    disable_api_termination = true;

    tags = {
      Name = "chutney-attic-server";
    };
  };

  # Generate a public IP
  #
  # Note: We aren't using `associate_public_ip_address = true;` in `aws_instance` because that will generate a new
  # IP when a new instance is created.
  resource.aws_eip."chutney" = { };

  # Associate the IP with the instance.
  #
  # Note: `resource.aws_eip.chutney` can mention `instance` in its configuration to associate to, but
  # that would mean eip will be destroyed along with the instance.
  resource.aws_eip_association."chutney" = {
    instance_id   = "\${aws_instance.chutney.id}";
    allocation_id = "\${aws_eip.chutney.id}";
  };

  # Old storage backend: kept for rollback/reference, not used by atticd.
  # Terraform must never delete it.
  resource.aws_s3_bucket.chutney_attic_cache = {
    bucket = "chutney-attic-cache-1";
    # Destroy bucket despite it being non-empty
    force_destroy = false;
    lifecycle.prevent_destroy = true;
    tags = {
      Name = "chutney-attic-cache-old";
    };
  };

  # Storage backend
  resource.aws_s3_bucket.chutney_attic_cache_new = {
    bucket = "chutney-attic-cache-2";
    # Destroy bucket despite it being non-empty
    force_destroy = false;
    tags = {
      Name = "chutney-attic-cache";
    };
  };

  resource.aws_iam_instance_profile.chutney_profile = {
    role = "\${aws_iam_role.chutney_ec2_role.name}";
  };

  resource.aws_iam_role.chutney_ec2_role = {
    name = "chutney-ec2-role";
    assume_role_policy = builtins.toJSON {
      Version = "2012-10-17";
      Statement = [
        {
          Action = "sts:AssumeRole";
          Effect = "Allow";
          Principal.Service = "ec2.amazonaws.com";
        }
      ];
    };
  };

  resource.aws_s3_bucket_policy.allow_chutney = {
    bucket = "\${aws_s3_bucket.chutney_attic_cache_new.id}";
    policy = "\${data.aws_iam_policy_document.allow_chutney.json}";
  };

  data.aws_iam_policy_document.allow_chutney = {
    statement = {
      principals = {
        type = "AWS";
        identifiers = [ "\${aws_iam_role.chutney_ec2_role.arn}" ];
      };

      actions = [ "s3:GetObject" "s3:PutObject" "s3:DeleteObject" "s3:ListBucket" ];

      resources = [
        "\${aws_s3_bucket.chutney_attic_cache_new.arn}"
        "\${aws_s3_bucket.chutney_attic_cache_new.arn}/*"
      ];
    };
  };

  output."chutney_public_ip".value = "\${aws_eip.chutney.public_ip}";
}
