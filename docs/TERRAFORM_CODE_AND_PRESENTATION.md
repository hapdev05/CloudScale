# Terraform Workflow, Code Walkthrough & English Presentation Guide

Tài liệu này tổng hợp **luồng hoạt động (workflow)** của toàn bộ thư mục `terraform/`, **giải thích chi tiết từng dòng/khối code** trong cả 10 tệp `.tf`, và **kịch bản thuyết trình bằng tiếng Anh kèm phụ đề tiếng Việt** phục vụ bảo vệ đồ án **CloudScale (CloudAutoScale)**.

---

## 1. Workflow Tổng Thể Của Các File Terraform

### 1.1 Cách Terraform đọc và thực thi các tệp `.tf`
Terraform **không chạy tuần tự theo thứ tự tên file từ A–Z**. Khi bạn chạy `terraform plan` hoặc `terraform apply` trong thư mục `terraform/`, Terraform sẽ:
1. **Nạp toàn bộ các tệp `.tf`** trong cùng thư mục thành một cấu hình hợp nhất.
2. **Phân tích các tham chiếu (references)** giữa các tài nguyên (ví dụ `aws_vpc.main.id`, `aws_db_instance.mysql.address`) để dựng **Đồ thị phụ thuộc có hướng không chu trình — DAG (Directed Acyclic Graph)**.
3. **Sắp xếp thứ tự tạo song song hoặc nối tiếp** dựa trên DAG: tài nguyên nào không phụ thuộc nhau (như `aws_lb` và `aws_db_instance`) có thể được tạo song song; tài nguyên nào tham chiếu đầu ra của tài nguyên khác (như `aws_launch_template` cần `aws_db_instance.mysql.address`) sẽ tự động đợi tài nguyên kia hoàn tất trước.
4. **Lưu trạng thái thực tế vào `terraform.tfstate`** để lần chạy sau biết cần tạo mới, cập nhật hay xóa (`terraform destroy`).

### 1.2 Sơ đồ phụ thuộc giữa 10 file Terraform

```mermaid
flowchart TD
    P["provider.tf (AWS Provider & default_tags)"] --> V["variables.tf (Region, CIDR, Instance, DB vars)"]
    V --> VPC["vpc.tf (VPC, IGW, 6 Subnets, Public Route Table)"]
    VPC --> SG["security-group.tf (alb_sg -> ec2_sg -> rds_sg)"]
    VPC --> RDS["rds.tf (DB Subnet Group + RDS MySQL 8.4)"]
    SG --> RDS
    VPC --> ALB["load-balancer.tf (ALB, Target Group :5000, Listener :80)"]
    SG --> ALB
    SG --> LT["launch-template.tf (Ubuntu AMI + user_data + DB host)"]
    RDS --> LT
    LT --> ASG["auto-scaling.tf (ASG min=1/max=4 + Target Tracking 50%)"]
    ALB --> ASG
    VPC --> ASG
    ASG --> CW["cloudwatch.tf (HighCPU >= 70%, LowCPU <= 30%)"]
    ALB --> OUT["outputs.tf (alb_dns_name, rds_endpoint, asg_name)"]
    RDS --> OUT
    ASG --> OUT
```

### 1.3 Vòng đời câu lệnh vận hành

| Bước | Lệnh | Tác dụng trong workflow |
|---|---|---|
| 1 | `terraform init` | Tải plugin `hashicorp/aws` (`~> 5.0`) và khởi tạo thư mục `.terraform/`. |
| 2 | `terraform plan` | Đọc `*.tf` và đối chiếu `terraform.tfstate` với AWS thật để in kế hoạch thay đổi (chưa tạo tài nguyên). |
| 3 | `terraform apply` | Tạo toàn bộ hạ tầng AWS theo thứ tự DAG (~3–5 phút) và xuất 5 giá trị ở `outputs.tf`. |
| 4 | `terraform destroy` | Xóa toàn bộ tài nguyên theo **thứ tự ngược lại** của DAG (xóa ASG/ALB/EC2 trước, sau đó RDS, SG, Subnet, IGW, VPC) để ngắt chi phí AWS. |

---

## 2. Giải Thích Chi Tiết Code Từng File Terraform

### 2.1 `provider.tf` — Khai báo phiên bản & nhà cung cấp AWS

- **Khối `terraform { ... }` (dòng 1–9):**
  - `required_version = ">= 1.0.0"`: Yêu cầu Terraform CLI từ bản `1.0.0` trở lên.
  - `required_providers`: Khai báo sử dụng AWS Provider chính thức `hashicorp/aws` với ràng buộc phiên bản `~> 5.0` (tức `>= 5.0` và `< 6.0`).
- **Khối `provider "aws" { ... }` (dòng 11–21):**
  - `region = var.aws_region`: Lấy Region từ biến đầu vào (mặc định `ap-southeast-1` — Singapore).
  - `default_tags`: Tự động gắn 3 nhãn (`Project = "CloudAutoScale"`, `Environment = "Production"`, `ManagedBy = "Terraform"`) lên mọi tài nguyên AWS hỗ trợ tag mà không cần lặp lại trong từng file.

---

### 2.2 `variables.tf` — Tham số hóa cấu hình

Định nghĩa 7 biến đầu vào (dòng 1–42) giúp tái sử dụng code cho nhiều môi trường:
- `aws_region` (`"ap-southeast-1"`): Vùng triển khai AWS.
- `project_name` (`"cloudautoscale"`): Tiền tố đặt tên cho toàn bộ VPC, SG, ALB, ASG, RDS.
- `vpc_cidr` (`"10.0.0.0/16"`): Dải IP riêng của VPC (65,536 địa chỉ).
- `instance_type` (`"t3.micro"`): Cấu hình máy ảo EC2 cho backend.
- `db_name` (`"cloudautoscale_db"`), `db_username` (`"admin"`): Tên database và tài khoản quản trị RDS.
- `db_password`: Mật khẩu RDS, có thuộc tính `sensitive = true` để Terraform ẩn giá trị khỏi log terminal khi chạy `plan`/`apply`. *(Lưu ý bảo mật: hiện đang đặt giá trị mặc định trong file; khi triển khai thực tế nên truyền qua `terraform.tfvars` không commit lên Git hoặc biến môi trường `TF_VAR_db_password`).*

---

### 2.3 `vpc.tf` — Thiết kế mạng VPC & phân vùng Subnet

1. **`aws_vpc.main` (dòng 1–9):** Tạo VPC `10.0.0.0/16`, bật `enable_dns_support = true` và `enable_dns_hostnames = true` để các EC2 và endpoint RDS có tên miền nội bộ phân giải được.
2. **`aws_internet_gateway.gw` (dòng 12–18):** Cổng kết nối Internet cho toàn VPC.
3. **6 Subnets chia đều qua 2 Availability Zones (`ap-southeast-1a` và `ap-southeast-1b`) (dòng 21–86):**
   - `public_1` (`10.0.1.0/24`, AZ A) & `public_2` (`10.0.2.0/24`, AZ B): Bật `map_public_ip_on_launch = true` để ALB và các EC2 backend nhận IP công cộng.
   - `private_app_1` (`10.0.10.0/24`, AZ A) & `private_app_2` (`10.0.11.0/24`, AZ B): Hai subnet ứng dụng riêng tư được khởi tạo sẵn trong VPC nhưng **chưa gắn route table và chưa được ASG sử dụng** (vì EC2 đang chạy ở `public_1`/`public_2` để tránh chi phí NAT Gateway khi `user_data` tải GitHub/npm).
   - `private_db_1` (`10.0.20.0/24`, AZ A) & `private_db_2` (`10.0.21.0/24`, AZ B): Hai subnet riêng tư dành cho Amazon RDS (không có đường ra Internet).
4. **Định tuyến Public (dòng 89–111):** `aws_route_table.public` định tuyến mọi lưu lượng `0.0.0.0/0` ra `aws_internet_gateway.gw.id`, và gắn vào `public_1`, `public_2` thông qua `aws_route_table_association`.

---

### 2.4 `security-group.tf` — Tường lửa 3 lớp (Least Privilege)

Thiết lập chuỗi tin cậy từ ngoài vào trong thông qua **tham chiếu Security Group** thay vì IP tĩnh:
1. **`alb_sg` (dòng 2–26):**
   - *Inbound:* Cho phép HTTP cổng `80` từ Internet (`0.0.0.0/0`).
   - *Outbound:* Cho phép đi ra toàn bộ (`protocol = "-1"`).
2. **`ec2_sg` (dòng 29–61):**
   - *Inbound:* Chỉ cho phép cổng `5000` (Express API) từ tài nguyên mang **`aws_security_group.alb_sg.id`** (tức chỉ ALB mới gọi được ứng dụng backend). Ngoài ra mở cổng `22` (SSH) từ `0.0.0.0/0` phục vụ debug trong quá trình đồ án.
   - *Outbound:* Cho phép đi ra ngoài để tải gói cài đặt từ Internet và kết nối tới RDS.
3. **`rds_sg` (dòng 64–88):**
   - *Inbound:* Chỉ cho phép cổng `3306` (MySQL) từ tài nguyên mang **`aws_security_group.ec2_sg.id`**. Internet không thể truy cập trực tiếp vào database.
   - *Outbound:* Khối `egress` trong code hiện cho phép `0.0.0.0/0` (dù comment dòng 78 ghi `"Deny all outbound"` — lưu ý trung thực khi đọc code).

---

### 2.5 `rds.tf` — Cơ sở dữ liệu Amazon RDS MySQL

1. **`aws_db_subnet_group.rds` (dòng 2–9):** Gom `private_db_1` và `private_db_2` thành nhóm subnet cho RDS (bắt buộc tối thiểu 2 AZ trên AWS).
2. **`aws_db_instance.mysql` (dòng 12–34):**
   - `identifier = "cloudautoscale-db"`, `instance_class = "db.t3.micro"`.
   - `allocated_storage = 20`, `max_allocated_storage = 50`: Dung lượng ban đầu 20 GB, tự tăng tối đa 50 GB khi dữ liệu đầy.
   - `engine = "mysql"`, `engine_version = "8.4"`, `engine_lifecycle_support = "open-source-rds-extended-support-disabled"`: Dùng MySQL 8.4 LTS và tắt chế độ Extended Support để không phát sinh phí hỗ trợ mở rộng (tránh chi phí của MySQL 8.0 khi hết standard support).
   - `publicly_accessible = false`: Đảm bảo RDS không có Public IP.
   - `skip_final_snapshot = true`: Cho phép `terraform destroy` xóa DB ngay lập tức mà không giữ lại bản snapshot tính phí lưu trữ.

---

### 2.6 `load-balancer.tf` — Application Load Balancer & Health Check

1. **`aws_lb.main` (dòng 2–12):** Tạo ALB tên `cloudautoscale-alb` loại `application` (Layer 7), `internal = false` (hướng Internet), gắn `alb_sg` và đặt trên 2 public subnets (`public_1`, `public_2`).
2. **`aws_lb_target_group.app` (dòng 15–37):**
   - Tên `cloudautoscale-tg`, nhận HTTP ở cổng `5000`, `target_type = "instance"`.
   - Khối `health_check`: ALB gọi `GET /healthcheck` cổng `5000` mỗi **`15` giây**, timeout `5` giây, cần **`2` lần** HTTP `200` liên tiếp để coi là `Healthy` (~30s), và **`3` lần** thất bại liên tiếp để đánh dấu `Unhealthy` (~45s) và ngừng gửi request tới máy chủ lỗi.
3. **`aws_lb_listener.http` (dòng 40–49):** Lắng nghe cổng `80` (HTTP) và `forward` toàn bộ request vào `aws_lb_target_group.app.arn`.

---

### 2.7 `launch-template.tf` — Khuôn mẫu khởi tạo EC2 & Bootstrap `user_data`

1. **`data "aws_ami" "ubuntu"` (dòng 2–15):** Truy vấn động AMI **Ubuntu 22.04 LTS (Jammy)** mới nhất từ Canonical (`owners = ["099720109477"]`).
2. **`aws_launch_template.app` (dòng 18–75):**
   - `name_prefix = "cloudautoscale-lt-"`, `instance_type = var.instance_type`, `key_name = "cloudautoscale-key"`.
   - `network_interfaces`: Gắn IP công cộng (`associate_public_ip_address = true`) và Security Group `ec2_sg`.
   - `user_data` (mã hóa `base64encode`, chạy 1 lần lúc instance mới boot lần đầu):
     - Ghi toàn bộ log khởi động ra `/var/log/user-data.log` (`exec > /var/log/user-data.log 2>&1; set -x`).
     - Cập nhật `apt`, cài `git`, `curl`, và **Node.js 18 LTS** từ NodeSource.
     - Clone source code từ `https://github.com/hapdev05/CloudScale.git` vào `/home/ubuntu/app`.
     - Tự động sinh file `backend/.env` bằng cách inject trực tiếp `DB_HOST=${aws_db_instance.mysql.address}` cùng `DB_USER`, `DB_PASSWORD`, `DB_NAME`, `PORT=5000`.
     - Chạy `npm install` và khởi chạy server nền với `nohup npm start > app.log 2>&1 &`.
   - `lifecycle { create_before_destroy = true }`: Khi Launch Template thay đổi, tạo bản mới trước khi xóa bản cũ để không làm gián đoạn ASG.

---

### 2.8 `auto-scaling.tf` — Tự động mở rộng & thu hẹp EC2

1. **`aws_autoscaling_group.main` (dòng 2–28):**
   - Triển khai EC2 trên 2 vùng khả dụng `public_1`, `public_2`, tự động đăng ký vào `aws_lb_target_group.app.arn`.
   - `min_size = 1`, `desired_capacity = 1`, `max_size = 4`: Luôn duy trì tối thiểu 1 máy, mở rộng tối đa 4 máy để kiểm soát chi phí.
   - `health_check_type = "ELB"` và `health_check_grace_period = 300`: ASG dựa vào kết quả `/healthcheck` của ALB để thay thế máy hỏng (Self-Healing), nhưng ân hạn **300 giây (5 phút)** đầu để EC2 mới có thời gian cài Node.js và chạy `npm install`.
   - Luôn dùng `version = "$Latest"` của Launch Template.
2. **`aws_autoscaling_policy.target_tracking_cpu` (dòng 31–43):**
   - Chính sách `TargetTrackingScaling` theo metric `ASGAverageCPUUtilization` với **`target_value = 50.0` (%)**.
   - AWS tự động tạo và quản lý các CloudWatch Alarm nội bộ để giữ mức CPU trung bình của cụm quanh 50%: scale-out nhanh khi CPU vượt 50% và scale-in thận trọng khi tải giảm.

---

### 2.9 `cloudwatch.tf` — Cảnh báo giám sát trực quan

Định nghĩa 2 CloudWatch Alarms theo metric `CPUUtilization` của namespace `AWS/EC2`, lọc theo `AutoScalingGroupName`:
1. **`high_cpu` (`cloudautoscale-HighCPU-ScaleOut`, dòng 2–17):** Chuyển sang `In alarm` khi CPU trung bình $\ge 70\%$ trong `1` chu kỳ `60` giây.
2. **`low_cpu` (`cloudautoscale-LowCPU-ScaleIn`, dòng 20–35):** Chuyển sang `In alarm` khi CPU trung bình $\le 30\%$ trong `2` chu kỳ liên tiếp, mỗi chu kỳ `120` giây (tổng 4 phút).

> **Điểm quan trọng khi trả lời vấn đáp:** Hai alarm trong `cloudwatch.tf` **không gắn `alarm_actions`**, nghĩa là chúng đóng vai trò đèn báo trực quan trên AWS Console khi demo. Cơ chế scale thực tế do **Target Tracking Scaling Policy (50%)** ở `auto-scaling.tf` đảm nhiệm.

---

### 2.10 `outputs.tf` — Xuất thông tin sau khi triển khai

In 5 đầu ra hữu ích ngay sau khi `terraform apply` hoàn tất (dòng 1–24):
- `alb_dns_name`: Địa chỉ DNS công cộng của ALB (dùng gán vào `NEXT_PUBLIC_API_URL` của Frontend và `TARGET_URL` của `k6`).
- `alb_zone_id`: Hosted Zone ID của ALB (hữu ích nếu trỏ tên miền Route 53).
- `rds_endpoint` & `rds_database_name`: Địa chỉ kết nối và tên DB MySQL trên RDS.
- `asg_name`: Tên thực tế của Auto Scaling Group (vì ASG dùng `name_prefix`).

---

## 3. Hướng Dẫn Thuyết Trình Tiếng Anh (Kèm Sub Tiếng Việt)

> Thời lượng trình bày phần Terraform gợi ý: **3 – 4 phút**. Nói chậm, rõ các từ khóa kỹ thuật (*VPC, Security Group, Launch Template, Target Tracking, Health Check*).

### 3.1 Mở đầu & Tổng quan Workflow (`provider.tf`, `variables.tf`)

**English:**
> "Hello everyone. In this part, I will walk you through how our AWS infrastructure is provisioned automatically as code using Terraform. All ten `.tf` files inside the `terraform` directory work together as a single dependency graph.
> First, `provider.tf` configures Terraform 1.0+ with the AWS provider version 5.x, targets the Singapore region `ap-southeast-1`, and applies default project tags to every resource. `variables.tf` centralizes parameters such as the VPC CIDR block `10.0.0.0/16`, EC2 instance type `t3.micro`, and database credentials with the password marked as sensitive."

**Sub tiếng Việt:**
> "Xin chào mọi người. Trong phần này, mình sẽ trình bày cách hạ tầng AWS được khởi tạo tự động dưới dạng mã nguồn bằng Terraform. Toàn bộ 10 tệp `.tf` trong thư mục `terraform` phối hợp với nhau như một đồ thị phụ thuộc duy nhất.
> Đầu tiên, `provider.tf` cấu hình Terraform 1.0+ với AWS Provider bản 5.x, chọn vùng Singapore `ap-southeast-1`, và tự động gắn tag dự án lên mọi tài nguyên. `variables.tf` tập trung các tham số như dải mạng VPC `10.0.0.0/16`, loại máy chủ EC2 `t3.micro`, và thông tin đăng nhập database với mật khẩu được đánh dấu bảo mật (`sensitive`)."

---

### 3.2 Mạng, Bảo mật & Cơ sở dữ liệu (`vpc.tf`, `security-group.tf`, `rds.tf`)

**English:**
> "Next, `vpc.tf` builds an isolated network spanning two Availability Zones for high availability, including two public subnets for the load balancer and EC2 nodes, and two private database subnets with no internet route.
> Security is enforced in `security-group.tf` using a three-tier chain of trust: the load balancer accepts HTTP port 80 from the internet, the EC2 backend only accepts port 5000 from the load balancer's security group, and the RDS database only accepts MySQL port 3306 from the EC2 security group.
> In `rds.tf`, we deploy a private Amazon RDS MySQL 8.4 `db.t3.micro` instance with auto-scaling storage up to 50 gigabytes and Extended Support disabled to avoid extra fees."

**Sub tiếng Việt:**
> "Tiếp theo, `vpc.tf` xây dựng một mạng cô lập trải dài trên hai Availability Zones để đảm bảo tính sẵn sàng cao, gồm hai public subnet cho bộ cân bằng tải và các node EC2, cùng hai private database subnet không có đường ra Internet.
> Bảo mật được thực thi trong `security-group.tf` theo chuỗi tin cậy ba lớp: bộ cân bằng tải nhận HTTP cổng 80 từ Internet, backend EC2 chỉ nhận cổng 5000 từ Security Group của bộ cân bằng tải, và cơ sở dữ liệu RDS chỉ nhận cổng MySQL 3306 từ Security Group của EC2.
> Trong `rds.tf`, nhóm triển khai một instance Amazon RDS MySQL 8.4 `db.t3.micro` riêng tư, dung lượng tự mở rộng tới 50 GB và tắt Extended Support để tránh phát sinh chi phí phụ."

---

### 3.3 Cân bằng tải & Tự động cài đặt EC2 (`load-balancer.tf`, `launch-template.tf`)

**English:**
> "Moving to the compute and traffic layer, `load-balancer.tf` creates the Application Load Balancer listening on port 80 and forwarding traffic to a Target Group on port 5000. It checks the `/healthcheck` endpoint every 15 seconds to ensure traffic only reaches healthy instances.
> Notice the dependency here: Terraform waits for RDS to finish first so it can inject the real RDS endpoint directly into `launch-template.tf`. Our Launch Template uses the latest Ubuntu 22.04 AMI and a `user_data` bash script that automatically installs Node.js 18, clones the backend code from GitHub, generates the `.env` file, and starts the Express server on boot."

**Sub tiếng Việt:**
> "Chuyển sang tầng tính toán và phân phối lưu lượng, `load-balancer.tf` tạo Application Load Balancer lắng nghe ở cổng 80 và chuyển tiếp request về Target Group ở cổng 5000. Nó kiểm tra endpoint `/healthcheck` mỗi 15 giây để đảm bảo lưu lượng chỉ đi tới các máy chủ khỏe mạnh.
> Điểm phụ thuộc đáng chú ý ở đây là Terraform sẽ đợi RDS tạo xong trước để truyền thẳng địa chỉ RDS thật vào `launch-template.tf`. Launch Template sử dụng AMI Ubuntu 22.04 mới nhất kèm script `user_data` tự động cài Node.js 18, tải code backend từ GitHub, tạo file `.env`, và khởi chạy server Express ngay khi máy khởi động."

---

### 3.4 Tự động mở rộng, Giám sát & Kết thúc (`auto-scaling.tf`, `cloudwatch.tf`, `outputs.tf`)

**English:**
> "Finally, `auto-scaling.tf` connects the Launch Template and the Target Group, maintaining between one and four EC2 instances with a 300-second health check grace period so new nodes have time to bootstrap. It uses a Target Tracking policy that keeps average CPU utilization around 50 percent—automatically scaling out during traffic spikes and scaling in when load drops.
> `cloudwatch.tf` defines HighCPU (>= 70%) and LowCPU (<= 30%) visual alarms for live monitoring on the AWS Console, while `outputs.tf` prints the ALB DNS name and RDS endpoint right after `terraform apply`. And after the demo, running a single `terraform destroy` command tears down the entire stack cleanly to keep cloud costs at zero. Thank you!"

**Sub tiếng Việt:**
> "Cuối cùng, `auto-scaling.tf` kết nối Launch Template với Target Group, duy trì từ 1 đến 4 máy chủ EC2 kèm thời gian ân hạn health check 300 giây để các node mới kịp khởi tạo. Nhóm sử dụng chính sách Target Tracking giữ mức CPU trung bình quanh 50% — tự động mở rộng khi tải tăng đột biến và thu hẹp lại khi tải giảm.
> `cloudwatch.tf` định nghĩa hai cảnh báo trực quan HighCPU (>= 70%) và LowCPU (<= 30%) để quan sát trực tiếp trên AWS Console, còn `outputs.tf` in ra địa chỉ DNS của ALB và endpoint RDS ngay sau lệnh `terraform apply`. Sau khi demo xong, chỉ cần một lệnh `terraform destroy` là toàn bộ hạ tầng được dọn sạch sẽ giúp chi phí đám mây bằng 0. Xin cảm ơn!"

---

### 3.5 Câu hỏi vấn đáp thường gặp (Q&A Quick Reference)

| Câu hỏi giảng viên có thể hỏi | Trả lời ngắn bằng tiếng Anh | Sub tiếng Việt |
|---|---|---|
| **1. Why are EC2 instances placed in public subnets instead of `private_app` subnets?** | "To avoid the hourly cost of a NAT Gateway in a student lab, EC2 instances use public subnets so their `user_data` script can pull Node.js and GitHub code from the Internet, while port 5000 remains locked to the ALB Security Group." | "Để tránh phí theo giờ của NAT Gateway trong môi trường thực hành, EC2 đặt ở public subnet giúp script `user_data` tải được Node.js và code từ GitHub, nhưng cổng 5000 vẫn khóa chặt chỉ nhận từ Security Group của ALB." |
| **2. Why is `health_check_grace_period` set to 300 seconds?** | "Because each fresh EC2 instance needs a few minutes to install Node.js 18, clone the repository, and run `npm install`. Without the 300-second grace period, the ASG would prematurely terminate booting instances." | "Vì mỗi EC2 mới cần vài phút để cài Node.js 18, clone repo và chạy `npm install`. Nếu không có 300 giây ân hạn, ASG sẽ tưởng máy lỗi và xóa nhầm khi máy đang cài đặt." |
| **3. Why don't the alarms in `cloudwatch.tf` trigger scaling directly?** | "Actual scaling is handled by AWS-managed alarms created automatically by the `TargetTrackingScaling` policy at 50% CPU in `auto-scaling.tf`. The alarms in `cloudwatch.tf` serve as visual indicators at 70% and 30% on the CloudWatch console." | "Việc scale thực tế do các alarm nội bộ mà chính sách `TargetTrackingScaling` (mức 50% CPU) ở `auto-scaling.tf` tự tạo đảm nhiệm. Hai alarm ở `cloudwatch.tf` đóng vai trò chỉ báo trực quan ở mốc 70% và 30% trên màn hình CloudWatch." |
| **4. Why use `engine_version = "8.4"` in `rds.tf`?** | "Because MySQL 8.0 standard support ended in July 2026 on AWS RDS, which would incur Extended Support fees. Using MySQL 8.4 LTS with Extended Support disabled keeps the demo cost-efficient." | "Vì MySQL 8.0 đã hết thời hạn hỗ trợ tiêu chuẩn trên AWS RDS từ tháng 7/2026 và sẽ bị tính thêm phí Extended Support. Dùng MySQL 8.4 LTS kèm tắt Extended Support giúp tránh phát sinh phí." |
| **5. What happens if two files reference each other?** | "Terraform resolves resource dependencies into a Directed Acyclic Graph. A cyclic dependency is rejected during `terraform plan`, ensuring a clean creation and destruction order." | "Terraform phân giải phụ thuộc tài nguyên thành đồ thị có hướng không chu trình (DAG). Nếu hai tài nguyên tham chiếu vòng nhau, `terraform plan` sẽ báo lỗi ngay để đảm bảo thứ tự tạo và hủy sạch sẽ." |
