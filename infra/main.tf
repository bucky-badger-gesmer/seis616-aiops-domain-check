# Domain Check, stage 2: separate web and database tiers.
#
#   Browser ──► ALB (public subnets, 2 AZs)
#                └──► Auto Scaling group of web servers (private subnets, 2 AZs)
#                      └──► MySQL 8.4 on its own EC2 (private subnet, 1 AZ)
#
# The web tier can now lose a server or add one. The database is still a single
# self-managed instance with no standby, replica or automated backups.

locals {
  name = "domain-check"
  azs  = ["us-east-1a", "us-east-1b"]
}

data "aws_region" "current" {}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# ---------------------------------------------------------------------------
# Network: a public and a private subnet in each of two Availability Zones.
# Private subnets reach the internet (package downloads) through one NAT gateway.
# ---------------------------------------------------------------------------

resource "aws_vpc" "main" {
  cidr_block           = "10.20.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${local.name}-vpc" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${local.name}-igw" }
}

resource "aws_subnet" "public" {
  count                   = length(local.azs)
  vpc_id                  = aws_vpc.main.id
  availability_zone       = local.azs[count.index]
  cidr_block              = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index)
  map_public_ip_on_launch = true

  tags = { Name = "${local.name}-public-${local.azs[count.index]}" }
}

resource "aws_subnet" "private" {
  count             = length(local.azs)
  vpc_id            = aws_vpc.main.id
  availability_zone = local.azs[count.index]
  cidr_block        = cidrsubnet(aws_vpc.main.cidr_block, 8, count.index + 10)

  tags = { Name = "${local.name}-private-${local.azs[count.index]}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = { Name = "${local.name}-public" }
}

resource "aws_route_table_association" "public" {
  count          = length(aws_subnet.public)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# One NAT gateway keeps the cost down; if its AZ fails, private servers in the
# other AZ keep serving but cannot download packages.
resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = { Name = "${local.name}-nat" }
}

resource "aws_nat_gateway" "main" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id
  tags          = { Name = "${local.name}-nat" }

  depends_on = [aws_internet_gateway.main]
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.main.id
  }

  tags = { Name = "${local.name}-private" }
}

resource "aws_route_table_association" "private" {
  count          = length(aws_subnet.private)
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}

# ---------------------------------------------------------------------------
# Security groups: internet ──80──► ALB ──80──► web ──3306──► db
# ---------------------------------------------------------------------------

resource "aws_security_group" "alb" {
  name        = "${local.name}-alb"
  description = "Domain Check load balancer: HTTP from anywhere"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-alb" }
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  security_group_id = aws_security_group.alb.id
  description       = "HTTP from anywhere"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "alb_to_web" {
  security_group_id            = aws_security_group.alb.id
  description                  = "HTTP to the web servers"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.web.id
}

resource "aws_security_group" "web" {
  name        = "${local.name}-web"
  description = "Domain Check web servers: HTTP from the load balancer only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-web" }
}

resource "aws_vpc_security_group_ingress_rule" "web_from_alb" {
  security_group_id            = aws_security_group.web.id
  description                  = "HTTP from the load balancer"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = aws_security_group.alb.id
}

resource "aws_vpc_security_group_egress_rule" "web_all" {
  security_group_id = aws_security_group.web.id
  description       = "MySQL, package downloads and AWS APIs"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_security_group" "db" {
  name        = "${local.name}-db"
  description = "Domain Check database: MySQL from the web servers only"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "${local.name}-db" }
}

resource "aws_vpc_security_group_ingress_rule" "db_from_web" {
  security_group_id            = aws_security_group.db.id
  description                  = "MySQL from the web servers"
  ip_protocol                  = "tcp"
  from_port                    = 3306
  to_port                      = 3306
  referenced_security_group_id = aws_security_group.web.id
}

resource "aws_vpc_security_group_egress_rule" "db_all" {
  security_group_id = aws_security_group.db.id
  description       = "Package downloads and AWS APIs"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# ---------------------------------------------------------------------------
# Database password: generated by Secrets Manager at apply time and written to
# SSM Parameter Store as a write-only value, so it never lands in Terraform
# state, the plan or user data. Both tiers read it at boot.
# ---------------------------------------------------------------------------

ephemeral "aws_secretsmanager_random_password" "db" {
  password_length            = 32
  require_each_included_type = true
  exclude_characters         = "\"'`\\$"
}

resource "aws_ssm_parameter" "db_password" {
  name             = "/${local.name}/db/app-password"
  description      = "MySQL password for the domaincheck user"
  type             = "SecureString"
  value_wo         = ephemeral.aws_secretsmanager_random_password.db.random_password
  value_wo_version = 1
}

# ---------------------------------------------------------------------------
# IAM: both tiers get Session Manager (no SSH) and read access to the password.
# ---------------------------------------------------------------------------

resource "aws_iam_role" "server" {
  for_each = toset(["web", "db"])
  name     = "${local.name}-${each.key}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "server_ssm" {
  for_each   = aws_iam_role.server
  role       = each.value.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "server_db_password" {
  for_each = aws_iam_role.server
  name     = "read-db-password"
  role     = each.value.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "ssm:GetParameter"
      Resource = aws_ssm_parameter.db_password.arn
    }]
  })
}

resource "aws_iam_instance_profile" "server" {
  for_each = aws_iam_role.server
  name     = each.value.name
  role     = each.value.name
}

# ---------------------------------------------------------------------------
# Database tier: MySQL 8.4 on one EC2 instance in a private subnet
# ---------------------------------------------------------------------------

resource "aws_instance" "db" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.db_instance_type
  subnet_id              = aws_subnet.private[0].id
  vpc_security_group_ids = [aws_security_group.db.id]
  iam_instance_profile   = aws_iam_instance_profile.server["db"].name
  monitoring             = true # 1-minute metrics for the alarms

  user_data = templatefile("${path.module}/user_data/db.sh.tftpl", {
    region             = data.aws_region.current.region
    db_password_param  = aws_ssm_parameter.db_password.name
    app_client_network = "10.20.%"
  })
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 16
    encrypted   = true
  }

  lifecycle {
    ignore_changes = [ami]
  }

  # The NAT route must exist before boot so the instance can download MySQL.
  depends_on = [aws_route_table_association.private, aws_iam_role_policy.server_db_password]

  tags = { Name = "${local.name}-db" }
}

# ---------------------------------------------------------------------------
# Web tier: Auto Scaling group behind an Application Load Balancer
# ---------------------------------------------------------------------------

resource "aws_lb" "web" {
  name               = local.name
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id
}

resource "aws_lb_target_group" "web" {
  name     = "${local.name}-web"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id

  deregistration_delay = 30

  # /health answers without touching the database, so a slow database does
  # not take every web server out of service.
  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.web.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.web.arn
  }
}

resource "aws_launch_template" "web" {
  name                   = "${local.name}-web"
  image_id               = data.aws_ssm_parameter.al2023.value
  instance_type          = var.web_instance_type
  vpc_security_group_ids = [aws_security_group.web.id]
  update_default_version = true

  iam_instance_profile {
    name = aws_iam_instance_profile.server["web"].name
  }

  # 1-minute metrics, so scaling and alarms react within minutes.
  monitoring {
    enabled = true
  }

  user_data = base64encode(templatefile("${path.module}/user_data/web.sh.tftpl", {
    region            = data.aws_region.current.region
    db_host           = aws_instance.db.private_ip
    db_password_param = aws_ssm_parameter.db_password.name
    app_repository    = var.app_repository
    app_ref           = var.app_ref
  }))

  metadata_options {
    http_tokens = "required"
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_type = "gp3"
      volume_size = 16
      encrypted   = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${local.name}-web" }
  }
}

resource "aws_autoscaling_group" "web" {
  name                      = "${local.name}-web"
  min_size                  = var.web_min_size
  max_size                  = var.web_max_size
  desired_capacity          = var.web_min_size
  vpc_zone_identifier       = aws_subnet.private[*].id
  target_group_arns         = [aws_lb_target_group.web.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 600

  # Group metrics (free, 1-minute) feed the "at maximum" alarm.
  enabled_metrics = ["GroupDesiredCapacity", "GroupInServiceInstances", "GroupMaxSize"]

  launch_template {
    id      = aws_launch_template.web.id
    version = aws_launch_template.web.latest_version
  }

  # A new launch template version (new app_ref, new user data) rolls the
  # servers one at a time instead of replacing them all at once.
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
      # A server boots and passes its health check in about 4 minutes. Without
      # this, warm-up defaults to the 10-minute health check grace period.
      instance_warmup = 300
    }
  }

  # desired_capacity only sets the starting size. After that the scaling
  # policy owns it, so a later apply does not shrink a scaled-out group.
  lifecycle {
    ignore_changes = [desired_capacity]
  }

  depends_on = [aws_route_table_association.private, aws_iam_role_policy.server_db_password]
}

# Scale out on requests per server, not CPU. In round 2 requests queued behind
# the gunicorn workers while CPU stayed near 50%, so a 60% CPU target never
# added a server. Latency was good at about 25,000 requests a minute per
# server and saturated near 41,500 (loadtest/results/).
resource "aws_autoscaling_policy" "web_requests" {
  name                   = "${local.name}-web-requests"
  autoscaling_group_name = aws_autoscaling_group.web.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = "${aws_lb.web.arn_suffix}/${aws_lb_target_group.web.arn_suffix}"
    }
    target_value = 20000
  }
}
