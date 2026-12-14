# CloudWatch Alarm: High CPU -> Scale-Out (CPU trung bình ASG >= 30% trong 2 phút liên tiếp)
resource "aws_cloudwatch_metric_alarm" "high_cpu" {
  alarm_name          = "${var.project_name}-HighCPU-ScaleOut"
  comparison_operator = "GreaterThanOrEqualToThreshold"
  evaluation_periods  = 1
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 60
  statistic           = "Average"
  threshold           = 5

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.main.name
  }

  alarm_description = "CPU trung bình ASG >= 30% trong 2 phút liên tiếp -> thêm 1 EC2"
  alarm_actions     = [aws_autoscaling_policy.scale_out.arn]
}

# CloudWatch Alarm: Low CPU -> Scale-In (CPU trung bình ASG <= 10% trong 3 phút liên tiếp)
resource "aws_cloudwatch_metric_alarm" "low_cpu" {
  alarm_name          = "${var.project_name}-LowCPU-ScaleIn"
  comparison_operator = "LessThanOrEqualToThreshold"
  evaluation_periods  = 3
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 60
  statistic           = "Average"
  threshold           = 2

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.main.name
  }

  alarm_description = "CPU trung bình ASG <= 10% trong 3 phút liên tiếp -> bớt 1 EC2"
  alarm_actions     = [aws_autoscaling_policy.scale_in.arn]
}
