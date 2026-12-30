source_filename = "kernel_image_group_and_address_capabilities"
target datalayout = "e-p:64:64:64-i1:8:8-i8:8:8-i16:16:16-i32:32:32-i64:64:64-f32:32:32-f64:64:64-v16:16:16-v24:32:32-v32:32:32-v48:64:64-v64:64:64-v96:128:128-v128:128:128-v192:256:256-v256:256:256-v512:512:512-v1024:1024:1024-n8:16:32"
target triple = "air64_v28-apple-macosx26.0.0"

%struct.Args = type { ptr addrspace(1), i32 }

define void @image_group_and_address(ptr addrspace(1) %line, ptr addrspace(1) %strip, ptr addrspace(2) noundef readonly "air-buffer-no-alias" %args, i32 noundef %gid) {
entry:
  %sum = tail call i32 @air.simd_sum.u.i32(i32 %gid)
  %total = tail call i32 @air.simd_prefix_exclusive_sum.u.i32(i32 %sum)
  %value = uitofp i32 %total to float
  %texel = insertelement <4 x float> zeroinitializer, float %value, i64 0
  tail call void @air.write_texture_1d.v4f32(ptr addrspace(1) %line, i32 %gid, <4 x float> %texel, i32 0, i32 2)
  tail call void @air.write_texture_buffer_1d.v4f32(ptr addrspace(1) %strip, i32 %gid, <4 x float> %texel, i32 2)
  %slot = getelementptr inbounds %struct.Args, ptr addrspace(2) %args, i64 0, i32 0
  %values = load ptr addrspace(1), ptr addrspace(2) %slot, align 8
  %at = zext i32 %gid to i64
  %element = getelementptr inbounds i32, ptr addrspace(1) %values, i64 %at
  store i32 %total, ptr addrspace(1) %element, align 4
  ret void
}

declare i32 @air.simd_sum.u.i32(i32)
declare i32 @air.simd_prefix_exclusive_sum.u.i32(i32)
declare void @air.write_texture_1d.v4f32(ptr addrspace(1), i32, <4 x float>, i32, i32)
declare void @air.write_texture_buffer_1d.v4f32(ptr addrspace(1), i32, <4 x float>, i32)

!air.kernel = !{!0}
!air.version = !{!20}
!air.language_version = !{!21}
!0 = !{ptr @image_group_and_address, !1, !2}
!1 = !{}
!2 = !{!3, !4, !5, !8}
!3 = !{i32 0, !"air.texture", !"air.location_index", i32 0, i32 1, !"air.write", !"air.arg_type_name", !"texture1d<float, write>", !"air.arg_name", !"line"}
!4 = !{i32 1, !"air.texture", !"air.location_index", i32 1, i32 1, !"air.write", !"air.arg_type_name", !"texture_buffer<float, write>", !"air.arg_name", !"strip"}
!5 = !{i32 2, !"air.indirect_buffer", !"air.buffer_size", i32 16, !"air.location_index", i32 0, i32 1, !"air.read", !"air.address_space", i32 2, !"air.struct_type_info", !6, !"air.arg_type_size", i32 16, !"air.arg_type_align_size", i32 8, !"air.arg_type_name", !"Args", !"air.arg_name", !"args"}
!6 = !{i32 0, i32 8, i32 0, !"uint", !"values", !"air.indirect_argument", !7, i32 8, i32 4, i32 0, !"uint", !"count", !"air.indirect_argument", !9}
!7 = !{i32 0, !"air.buffer", !"air.location_index", i32 0, i32 1, !"air.read_write", !"air.address_space", i32 1, !"air.arg_type_size", i32 4, !"air.arg_type_align_size", i32 4, !"air.arg_type_name", !"uint", !"air.arg_name", !"values"}
!8 = !{i32 3, !"air.thread_position_in_grid", !"air.arg_type_name", !"uint", !"air.arg_name", !"gid"}
!9 = !{i32 1, !"air.indirect_constant", !"air.location_index", i32 1, i32 1, !"air.arg_type_name", !"uint", !"air.arg_name", !"count"}
!20 = !{i32 2, i32 8, i32 0}
!21 = !{!"Metal", i32 4, i32 0, i32 0}
