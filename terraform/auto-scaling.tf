# Auto Scaling Group
resource "aws_autoscaling_group" "main" {
  name_prefix         = "${var.project_name}-asg-"
  vpc_zone_identifier = [aws_subnet.public_1.id, aws_subnet.public_2.id]
  target_group_arns   = [aws_lb_target_group.app.arn]

  min_size         = 1
  desired_capacity = 1
  max_size         = 4

  health_check_type         = "ELB"
  health_check_grace_period = 300

  # Group metrics (miễn phí, 1 phút): xem số EC2 InService/Desired tăng giảm trên CloudWatch
  metrics_granularity = "1Minute"
  enabled_metrics = [
    "GroupDesiredCapacity",
    "GroupInServiceInstances",
    "GroupPendingInstances",
    "GroupTerminatingInstances",
    "GroupTotalInstances",
  ]

  launch_template {
    id      = aws_launch_template.app.id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = "${var.project_name}-asg-instance"
    propagate_at_launch = true
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Scaling Policies được kích hoạt bởi CloudWatch Alarm (xem cloudwatch.tf).
# Khi alarm còn ở trạng thái ALARM, CloudWatch gọi lại policy mỗi phút;
# cooldown giữ khoảng cách giữa 2 lần scale để thấy rõ 1 -> 2 -> 3 EC2.

# Scale-Out: thêm 1 EC2 khi alarm HighCPU kích hoạt
resource "aws_autoscaling_policy" "scale_out" {
  name                   = "${var.project_name}-scale-out"
  policy_type            = "SimpleScaling"
  autoscaling_group_name = aws_autoscaling_group.main.name
  adjustment_type        = "ChangeInCapacity"
  scaling_adjustment     = 1
  cooldown               = 120
}

# Scale-In: bớt 1 EC2 khi alarm LowCPU kích hoạt (không xuống dưới min_size = 1)
resource "aws_autoscaling_policy" "scale_in" {
  name                   = "${var.project_name}-scale-in"
  policy_type            = "SimpleScaling"
  autoscaling_group_name = aws_autoscaling_group.main.name
  adjustment_type        = "ChangeInCapacity"
  scaling_adjustment     = -1
  cooldown               = 120
}
