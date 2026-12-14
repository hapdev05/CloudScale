# Subnet Group cho AWS RDS trong Private Subnet
resource "aws_db_subnet_group" "rds" {
  name       = "${var.project_name}-db-subnet-group"
  subnet_ids = [aws_subnet.private_db_1.id, aws_subnet.private_db_2.id]

  tags = {
    Name = "${var.project_name}-db-subnet-group"
  }
}

# AWS RDS MySQL Instance
resource "aws_db_instance" "mysql" {
  identifier            = "${var.project_name}-db"
  allocated_storage     = 20
  max_allocated_storage = 50
  engine                = "mysql"
  # MySQL 8.0 đã hết standard support trên RDS (31/07/2026): DB mới tạo bằng 8.0
  # sẽ bị tự động đưa vào RDS Extended Support (tính phí). Dùng 8.4 LTS.
  engine_version = "8.4"
  # Không bao giờ tự đăng ký Extended Support trả phí
  engine_lifecycle_support = "open-source-rds-extended-support-disabled"
  instance_class           = "db.t3.micro"
  db_name                  = var.db_name
  username                 = var.db_username
  password                 = var.db_password
  db_subnet_group_name     = aws_db_subnet_group.rds.name
  vpc_security_group_ids   = [aws_security_group.rds_sg.id]
  skip_final_snapshot      = true
  publicly_accessible      = false

  tags = {
    Name = "${var.project_name}-rds-mysql"
  }
}
