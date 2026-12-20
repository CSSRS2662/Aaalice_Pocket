import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/constants/api_constants.dart';
import '../../core/services/anlas_calculator.dart';
import '../../core/utils/focused_inpaint_utils.dart';
import '../../data/models/image/image_params.dart';
import '../../data/models/user/user_subscription.dart';
import 'image_generation_provider.dart';
import 'generation/image_workflow_controller.dart';
import 'subscription_provider.dart';

part 'cost_estimate_provider.g.dart';

class _GenerationCostInput {
  const _GenerationCostInput({
    required this.width,
    required this.height,
    required this.strength,
  });

  final int width;
  final int height;
  final double strength;
}

/// Resolves the dimensions used by both Anlas and Opus quota calculations.
({int width, int height}) resolveGenerationBillingSize({
  required int width,
  required int height,
  required bool maxEnhance,
}) {
  if (!maxEnhance) {
    return (width: width, height: height);
  }
  return E2eUpscale.resolveMaxEnhanceTargetSize(width, height);
}

class _BillingParamsSnapshot {
  const _BillingParamsSnapshot({
    required this.width,
    required this.height,
    required this.steps,
    required this.nSamples,
    required this.model,
    required this.action,
    required this.isInpainting,
    required this.strength,
    required this.inpaintStrength,
    required this.effectiveUpscaledEnhance,
    required this.effectiveSmea,
    required this.effectiveSmeaDyn,
    required this.hasOpusUsageLimit,
    required this.fixedSteps,
    required this.extraPerSampleCost,
    required this.extraPerRequestCost,
    required this.oneTimeCost,
  });

  factory _BillingParamsSnapshot.fromParams(ImageParams params) {
    final capabilities = params.capabilities;
    return _BillingParamsSnapshot(
      width: params.width,
      height: params.height,
      steps: params.steps,
      nSamples: params.nSamples,
      model: params.model,
      action: params.action,
      isInpainting: params.isInpainting,
      strength: params.strength,
      inpaintStrength: params.inpaintStrength,
      effectiveUpscaledEnhance: params.effectiveUpscaledEnhance,
      effectiveSmea: params.effectiveSmea,
      effectiveSmeaDyn: params.effectiveSmeaDyn,
      hasOpusUsageLimit: capabilities.hasOpusUsageLimit,
      fixedSteps: capabilities.fixedSettings?.steps,
      extraPerSampleCost: AnlasCalculator.resolvePreciseReferenceExtraCost(
        params,
      ),
      extraPerRequestCost: AnlasCalculator.resolveVibeReferenceExtraCost(
        params,
      ),
      oneTimeCost: AnlasCalculator.resolveVibeEncodingCost(params),
    );
  }

  final int width;
  final int height;
  final int steps;
  final int nSamples;
  final String model;
  final ImageGenerationAction action;
  final bool isInpainting;
  final double strength;
  final double inpaintStrength;
  final bool effectiveUpscaledEnhance;
  final bool effectiveSmea;
  final bool effectiveSmeaDyn;
  final bool hasOpusUsageLimit;
  final int? fixedSteps;
  final int extraPerSampleCost;
  final int extraPerRequestCost;
  final int oneTimeCost;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _BillingParamsSnapshot &&
          width == other.width &&
          height == other.height &&
          steps == other.steps &&
          nSamples == other.nSamples &&
          model == other.model &&
          action == other.action &&
          isInpainting == other.isInpainting &&
          strength == other.strength &&
          inpaintStrength == other.inpaintStrength &&
          effectiveUpscaledEnhance == other.effectiveUpscaledEnhance &&
          effectiveSmea == other.effectiveSmea &&
          effectiveSmeaDyn == other.effectiveSmeaDyn &&
          hasOpusUsageLimit == other.hasOpusUsageLimit &&
          fixedSteps == other.fixedSteps &&
          extraPerSampleCost == other.extraPerSampleCost &&
          extraPerRequestCost == other.extraPerRequestCost &&
          oneTimeCost == other.oneTimeCost;

  @override
  int get hashCode => Object.hash(
    width,
    height,
    steps,
    nSamples,
    model,
    action,
    isInpainting,
    strength,
    inpaintStrength,
    effectiveUpscaledEnhance,
    effectiveSmea,
    effectiveSmeaDyn,
    hasOpusUsageLimit,
    fixedSteps,
    extraPerSampleCost,
    extraPerRequestCost,
    oneTimeCost,
  );
}

_GenerationCostInput _resolveGenerationCostInputFromValues({
  required int width,
  required int height,
  required ImageGenerationAction action,
  required bool isInpainting,
  required double strength,
  required double inpaintStrength,
  required bool effectiveUpscaledEnhance,
  required ImageWorkflowState workflow,
  required FocusedInpaintGeometry? focusedMaskGeometry,
}) {
  if (workflow.focusedInpaintEnabled && isInpainting) {
    final sourceWidth =
        workflow.sourceImageWidth ?? workflow.sourceWidth ?? width;
    final sourceHeight =
        workflow.sourceImageHeight ?? workflow.sourceHeight ?? height;
    final contextCrop = workflow.focusedContextCrop;
    final focusedSelectionRect = workflow.focusedSelectionRect;
    final focusedGeometry = contextCrop != null
        ? FocusedInpaintUtils.resolveGeometryForCrop(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            crop: contextCrop,
          )
        : focusedSelectionRect == null
        ? focusedMaskGeometry
        : FocusedInpaintUtils.resolveGeometryForSelection(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            selectionRect: focusedSelectionRect,
            minContextMegaPixels: workflow.minimumContextMegaPixels,
          );
    if (focusedGeometry != null) {
      return _GenerationCostInput(
        width: focusedGeometry.requestWidth,
        height: focusedGeometry.requestHeight,
        strength: inpaintStrength,
      );
    }
  }

  // 增强 max 档：请求携带原图尺寸，但服务端按放大到 3.14MP 的面积计费。
  final billingSize = resolveGenerationBillingSize(
    width: width,
    height: height,
    maxEnhance: effectiveUpscaledEnhance,
  );

  return _GenerationCostInput(
    width: billingSize.width,
    height: billingSize.height,
    strength: switch (action) {
      ImageGenerationAction.img2img => strength,
      ImageGenerationAction.infill => inpaintStrength,
      ImageGenerationAction.generate => 1.0,
    },
  );
}

_GenerationCostInput _resolveGenerationCostInput(
  ImageParams params,
  ImageWorkflowState workflow,
  FocusedInpaintGeometry? focusedMaskGeometry,
) => _resolveGenerationCostInputFromValues(
  width: params.width,
  height: params.height,
  action: params.action,
  isInpainting: params.isInpainting,
  strength: params.strength,
  inpaintStrength: params.inpaintStrength,
  effectiveUpscaledEnhance: params.effectiveUpscaledEnhance,
  workflow: workflow,
  focusedMaskGeometry: focusedMaskGeometry,
);

/// Watches the per-image Anlas cost for the V5 Opus usage limit using only
/// billing-relevant fields, so prompt edits do not rebuild stamina widgets.
int? watchOpusUsageImageAnlas(WidgetRef ref) {
  final billing = ref.watch(
    generationParamsNotifierProvider.select(
      (params) => (
        hasOpusUsageLimit: params.capabilities.hasOpusUsageLimit,
        fixedSteps: params.capabilities.fixedSettings?.steps,
        width: params.width,
        height: params.height,
        steps: params.steps,
        action: params.action,
        isInpainting: params.isInpainting,
        strength: params.strength,
        inpaintStrength: params.inpaintStrength,
        effectiveUpscaledEnhance: params.effectiveUpscaledEnhance,
        effectiveSmea: params.effectiveSmea,
        effectiveSmeaDyn: params.effectiveSmeaDyn,
        model: params.model,
      ),
    ),
  );
  if (!billing.hasOpusUsageLimit) return null;
  final workflow = ref.watch(imageWorkflowControllerProvider);
  if (workflow.isUpscale) return null;
  final focusedMask = ref.watch(focusedInpaintMaskRequestSizeProvider);
  final input = _resolveGenerationCostInputFromValues(
    width: billing.width,
    height: billing.height,
    action: billing.action,
    isInpainting: billing.isInpainting,
    strength: billing.strength,
    inpaintStrength: billing.inpaintStrength,
    effectiveUpscaledEnhance: billing.effectiveUpscaledEnhance,
    workflow: workflow,
    focusedMaskGeometry: focusedMask,
  );
  final effectiveSteps = billing.fixedSteps ?? billing.steps;
  if (effectiveSteps > 28 ||
      input.width * input.height > AnlasCalculator.opusFreeMaxPixels) {
    return null;
  }
  final price = AnlasCalculator.calculateFromValues(
    width: input.width,
    height: input.height,
    steps: billing.steps,
    nSamples: 1,
    smea: billing.effectiveSmea,
    smeaDyn: billing.effectiveSmeaDyn,
    model: billing.model,
    strength: input.strength,
  );
  return price == AnlasCalculator.invalidCost || price <= 0 ? null : price;
}

/// The Anlas price of the free image a request takes from the V5 Opus usage
/// limit (its first image), which is what the limit is charged by. Null when
/// the current settings do not use the limit: another model, upscaling, more
/// than 1 MP or more than 28 steps (the Medium effort always sends 14).
int? opusUsageImageAnlas(
  ImageParams params,
  ImageWorkflowState workflow, {
  FocusedInpaintGeometry? focusedMaskGeometry,
}) {
  if (workflow.isUpscale || !params.capabilities.hasOpusUsageLimit) {
    return null;
  }
  final input = _resolveGenerationCostInput(
    params,
    workflow,
    focusedMaskGeometry,
  );
  final steps = params.capabilities.fixedSettings?.steps ?? params.steps;
  if (steps > 28 ||
      input.width * input.height > AnlasCalculator.opusFreeMaxPixels) {
    return null;
  }
  final price = AnlasCalculator.calculateFromValues(
    width: input.width,
    height: input.height,
    steps: params.steps,
    nSamples: 1,
    smea: params.effectiveSmea,
    smeaDyn: params.effectiveSmeaDyn,
    model: params.model,
    strength: input.strength,
  );
  return price == AnlasCalculator.invalidCost || price <= 0 ? null : price;
}

/// 聚焦重绘"仅蒙版"场景下的请求尺寸（轻量路径）。
///
/// 只解码蒙版求外接矩形，不做完整 prepareRequest 的裁剪/缩放/PNG 编码。
/// 依赖项用 select 收窄：蒙版引用与上下文参数不变时（例如只调整
/// steps/prompt），Riverpod 直接复用缓存结果，不会重复解码蒙版。
@riverpod
FocusedInpaintGeometry? focusedInpaintMaskRequestSize(Ref ref) {
  final needsMaskSize = ref.watch(
    imageWorkflowControllerProvider.select(
      (workflow) =>
          workflow.focusedInpaintEnabled &&
          workflow.focusedSelectionRect == null &&
          workflow.focusedContextCrop == null,
    ),
  );
  final isInpainting = ref.watch(
    generationParamsNotifierProvider.select((params) => params.isInpainting),
  );
  if (!needsMaskSize || !isInpainting) {
    return null;
  }

  final maskImage = ref.watch(
    generationParamsNotifierProvider.select((params) => params.maskImage),
  );
  if (maskImage == null) {
    return null;
  }

  final minContextMegaPixels = ref.watch(
    imageWorkflowControllerProvider.select(
      (workflow) => workflow.minimumContextMegaPixels,
    ),
  );
  return FocusedInpaintUtils.resolveGeometryForMask(
    maskImage: maskImage,
    minContextMegaPixels: minContextMegaPixels,
  );
}

/// 预估消耗 Provider
///
/// 根据当前参数实时计算预估的 Anlas 消耗
///
/// 计费逻辑：
/// - nSamples（批次数量）：应用内循环，每次是独立请求，每次都可享受 Opus 免费
/// - imagesPerRequest（批次大小）：单次请求生成多张，只有第一张免费
@riverpod
int estimatedCost(Ref ref) {
  final billing = ref.watch(
    generationParamsNotifierProvider.select(_BillingParamsSnapshot.fromParams),
  );
  final workflow = ref.watch(imageWorkflowControllerProvider);
  final imagesPerRequest = ref.watch(imagesPerRequestProvider);
  final subscription = ref.watch(
    subscriptionNotifierProvider.select((state) => state.subscription),
  );
  final subscriptionTier = subscription?.isOpus == true
      ? AnlasCalculator.opusTier
      : 0;
  // V5 的 Opus 免费额度是随时间回充的配额池，透支后按正常价扣 Anlas。
  final opusQuotaExhausted = subscription?.usage?.isExhausted ?? false;

  if (workflow.isUpscale) {
    if (workflow.upscale.backend != UpscaleBackend.novelai) {
      return 0;
    }

    final inputWidth = workflow.sourceWidth ?? billing.width;
    final inputHeight = workflow.sourceHeight ?? billing.height;
    return AnlasCalculator.calculateNovelAiUpscaleCost(
      inputWidth: inputWidth,
      inputHeight: inputHeight,
      scale: 2,
      subscriptionTier: subscriptionTier,
    );
  }

  final batchCount = billing.nSamples;
  final batchSize = imagesPerRequest;
  if (batchCount <= 0 || batchSize <= 0) {
    return 0;
  }

  final requestInput = _resolveGenerationCostInputFromValues(
    width: billing.width,
    height: billing.height,
    action: billing.action,
    isInpainting: billing.isInpainting,
    strength: billing.strength,
    inpaintStrength: billing.inpaintStrength,
    effectiveUpscaledEnhance: billing.effectiveUpscaledEnhance,
    workflow: workflow,
    focusedMaskGeometry: ref.watch(focusedInpaintMaskRequestSizeProvider),
  );
  return AnlasCalculator.calculateRequestCost(
    width: requestInput.width,
    height: requestInput.height,
    steps: billing.steps,
    batchCount: batchCount,
    batchSize: batchSize,
    smea: billing.effectiveSmea,
    smeaDyn: billing.effectiveSmeaDyn,
    model: billing.model,
    subscriptionTier: subscriptionTier,
    opusQuotaExhausted: opusQuotaExhausted,
    strength: requestInput.strength,
    extraPerSampleCost: billing.extraPerSampleCost,
    extraPerRequestCost: billing.extraPerRequestCost,
    oneTimeCost: billing.oneTimeCost,
  );
}

/// 是否免费生成 Provider
///
/// 只有总消耗为 0 时才是免费
@riverpod
bool isFreeGeneration(Ref ref) {
  final cost = ref.watch(estimatedCostProvider);
  return cost == 0;
}

/// 余额是否不足 Provider
@riverpod
bool isBalanceInsufficient(Ref ref) {
  final balance = ref.watch(anlasBalanceProvider);
  final cost = ref.watch(estimatedCostProvider);

  if (balance == null) return false; // 未加载时不显示警告
  return balance < cost;
}
