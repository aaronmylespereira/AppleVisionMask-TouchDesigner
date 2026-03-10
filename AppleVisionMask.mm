#include "AppleVisionMask.h"
#include <iostream>
#include <algorithm>

extern "C"
{
	DLLEXPORT
	void
	FillTOPPluginInfo(TD::TOP_PluginInfo *info)
	{
		if (!info->setAPIVersion(TD::TOPCPlusPlusAPIVersion))
		{
			return;
		}
		info->executeMode = TD::TOP_ExecuteMode::CPUMem;

		info->customOPInfo.opType->setString("Applevisionmask");
		info->customOPInfo.opLabel->setString("Apple Vision Mask");
		info->customOPInfo.opIcon->setString("AVM");
		info->customOPInfo.authorName->setString("Author Name");
		info->customOPInfo.authorEmail->setString("email@email.com");

		info->customOPInfo.minInputs = 1;
		info->customOPInfo.maxInputs = 1;
	}

	DLLEXPORT
	TD::TOP_CPlusPlusBase*
	CreateTOPInstance(const TD::OP_NodeInfo* info, TD::TOP_Context *context)
	{
		return new AppleVisionMask(info, context);
	}

	DLLEXPORT
	void
	DestroyTOPInstance(TD::TOP_CPlusPlusBase* instance, TD::TOP_Context *context)
	{
		delete (AppleVisionMask*)instance;
	}
};

AppleVisionMask::AppleVisionMask(const TD::OP_NodeInfo* info, TD::TOP_Context* context) : myContext(context), myExecuteCount(0)
{
	currentQualityLevel = 1;
	segmentationRequest = [[VNGeneratePersonSegmentationRequest alloc] init];
	segmentationRequest.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelBalanced;
	segmentationRequest.outputPixelFormat = kCVPixelFormatType_OneComponent8;

	processingQueue = dispatch_queue_create("com.applevisionmask.processing",
											DISPATCH_QUEUE_SERIAL);
}

AppleVisionMask::~AppleVisionMask()
{
	// Wait for any in-flight processing to complete before destroying
	dispatch_sync(processingQueue, ^{});

	if (inputPool) {
		CVPixelBufferPoolRelease(inputPool);
	}
}

void
AppleVisionMask::getGeneralInfo(TD::TOP_GeneralInfo* ginfo, const TD::OP_Inputs* inputs, void* reserved1)
{
	ginfo->cookEveryFrame = true;
}

void
AppleVisionMask::ensurePool(size_t width, size_t height)
{
	if (inputPool && inputPoolW == width && inputPoolH == height) return;

	if (inputPool) {
		CVPixelBufferPoolRelease(inputPool);
		inputPool = nullptr;
	}

	NSDictionary* poolAttrs = @{
		(NSString*)kCVPixelBufferPoolMinimumBufferCountKey: @3
	};
	NSDictionary* bufferAttrs = @{
		(NSString*)kCVPixelBufferWidthKey: @(width),
		(NSString*)kCVPixelBufferHeightKey: @(height),
		(NSString*)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
		(NSString*)kCVPixelBufferIOSurfacePropertiesKey: @{}
	};

	CVPixelBufferPoolCreate(kCFAllocatorDefault,
							(__bridge CFDictionaryRef)poolAttrs,
							(__bridge CFDictionaryRef)bufferAttrs,
							&inputPool);
	inputPoolW = width;
	inputPoolH = height;
}

void
AppleVisionMask::runSegmentation(CVPixelBufferRef inputBuffer, int qualityLevel)
{
	@autoreleasepool {
		VNGeneratePersonSegmentationRequest* request = [[VNGeneratePersonSegmentationRequest alloc] init];
		request.outputPixelFormat = kCVPixelFormatType_OneComponent8;

		switch (qualityLevel) {
			case 0: request.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelAccurate; break;
			case 1: request.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelBalanced; break;
			case 2: request.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelFast; break;
			default: request.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelBalanced; break;
		}

		VNImageRequestHandler* handler = [[VNImageRequestHandler alloc] initWithCVPixelBuffer:inputBuffer options:@{}];
		NSError* error = nil;
		[handler performRequests:@[request] error:&error];

		if (!error && request.results.count > 0)
		{
			VNPixelBufferObservation* observation = request.results.firstObject;
			CVPixelBufferRef maskBuf = observation.pixelBuffer;

			if (maskBuf)
			{
				CVPixelBufferLockBaseAddress(maskBuf, kCVPixelBufferLock_ReadOnly);

				size_t mw = CVPixelBufferGetWidth(maskBuf);
				size_t mh = CVPixelBufferGetHeight(maskBuf);
				uint8_t* maskData = (uint8_t*)CVPixelBufferGetBaseAddress(maskBuf);
				size_t maskBPR = CVPixelBufferGetBytesPerRow(maskBuf);

				{
					std::lock_guard<std::mutex> lock(maskMutex);
					cachedMaskW = mw;
					cachedMaskH = mh;
					cachedMaskData.resize(mw * mh);
					for (size_t y = 0; y < mh; ++y) {
						memcpy(cachedMaskData.data() + y * mw, maskData + y * maskBPR, mw);
					}
				}

				CVPixelBufferUnlockBaseAddress(maskBuf, kCVPixelBufferLock_ReadOnly);
				hasCachedMask.store(true);
			}
		}

		CVPixelBufferRelease(inputBuffer);
		isProcessing.store(false);
	}
}

void
AppleVisionMask::setupParameters(TD::OP_ParameterManager* manager, void* reserved1)
{
	// Opacity
	{
		TD::OP_NumericParameter np;
		np.name = "Opacity";
		np.label = "Background Opacity";
		np.defaultValues[0] = 1.0;
		np.minSliders[0] = 0.0;
		np.maxSliders[0] = 1.0;
		np.minValues[0] = 0.0;
		np.maxValues[0] = 1.0;
		np.clampMins[0] = true;
		np.clampMaxes[0] = true;
		manager->appendFloat(np);
	}

	// Output Mode
	{
		TD::OP_StringParameter sp;
		sp.name = "Outputmode";
		sp.label = "Output Mode";
		sp.defaultValue = "Maskonly";
		const char* names[] = { "Composited", "Maskonly" };
		const char* labels[] = { "Composited (White Silhouette)", "Mask Only (Alpha 8-bit)" };
		manager->appendMenu(sp, 2, names, labels);
	}

	// Quality Level
	{
		TD::OP_StringParameter sp;
		sp.name = "Quality";
		sp.label = "Vision Quality";
		sp.defaultValue = "Balanced";
		const char* names[] = { "Accurate", "Balanced", "Fast" };
		const char* labels[] = { "Accurate", "Balanced", "Fast" };
		manager->appendMenu(sp, 3, names, labels);
	}

	// Process Interval (frame skip)
	{
		TD::OP_NumericParameter np;
		np.name = "Processinterval";
		np.label = "Process Every N Frames";
		np.defaultValues[0] = 1;
		np.minSliders[0] = 1;
		np.maxSliders[0] = 10;
		np.minValues[0] = 1;
		np.maxValues[0] = 30;
		np.clampMins[0] = true;
		np.clampMaxes[0] = true;
		manager->appendInt(np);
	}

	// Output Resolution
	{
		TD::OP_StringParameter sp;
		sp.name = "Nativeresolution";
		sp.label = "Output Resolution";
		sp.defaultValue = "Input";
		const char* names[] = { "Input", "Native" };
		const char* labels[] = { "Match Input Resolution", "Native Mask Resolution (Faster)" };
		manager->appendMenu(sp, 2, names, labels);
	}
}

void
AppleVisionMask::pulsePressed(const char* name, void* reserved1)
{
}

void
AppleVisionMask::execute(TD::TOP_Output* output, const TD::OP_Inputs* inputs, void* reserved1)
{
	myExecuteCount++;

	// 1. Read parameters
	double opacityVal = inputs->getParDouble("Opacity");
	int outputModeIndex = inputs->getParInt("Outputmode");
	int qualityIndex = inputs->getParInt("Quality");
	int processInterval = std::max(1, inputs->getParInt("Processinterval"));
	int nativeRes = inputs->getParInt("Nativeresolution"); // 0=Input, 1=Native

	if (qualityIndex != currentQualityLevel) {
		currentQualityLevel = qualityIndex;
	}

	int opacityInt = (int)(opacityVal * 256.0);

	// 2. Get input
	if (inputs->getNumInputs() <= 0) return;
	const TD::OP_TOPInput* input = inputs->getInputTOP(0);
	if (!input) return;

	TD::OP_TOPInputDownloadOptions downloadOpts;
	downloadOpts.pixelFormat = TD::OP_PixelFormat::BGRA8Fixed;
	downloadOpts.verticalFlip = true;

	TD::OP_SmartRef<TD::OP_TOPDownloadResult> downloadResult = input->downloadTexture(downloadOpts, nullptr);
	if (!downloadResult) return;

	size_t width = downloadResult->textureDesc.width;
	size_t height = downloadResult->textureDesc.height;

	// 3. Decide whether to run segmentation this frame
	frameCounter++;
	bool shouldProcess = (frameCounter % processInterval == 0) || !hasCachedMask.load();

	if (shouldProcess && !isProcessing.load())
	{
		ensurePool(width, height);
		CVPixelBufferRef poolBuffer = nullptr;
		CVReturn cvResult = CVPixelBufferPoolCreatePixelBuffer(nullptr, inputPool, &poolBuffer);

		if (cvResult == kCVReturnSuccess && poolBuffer)
		{
			CVPixelBufferLockBaseAddress(poolBuffer, 0);
			uint8_t* destData = (uint8_t*)CVPixelBufferGetBaseAddress(poolBuffer);
			size_t destBPR = CVPixelBufferGetBytesPerRow(poolBuffer);
			uint8_t* srcData = (uint8_t*)downloadResult->getData();
			size_t srcBPR = width * 4;

			for (size_t y = 0; y < height; ++y) {
				memcpy(destData + y * destBPR, srcData + y * srcBPR, srcBPR);
			}
			CVPixelBufferUnlockBaseAddress(poolBuffer, 0);

			if (!hasCachedMask.load()) {
				// First frame: process synchronously so we have output immediately
				runSegmentation(poolBuffer, currentQualityLevel);
			} else {
				// Subsequent frames: process async, output cached mask
				isProcessing.store(true);
				int ql = currentQualityLevel;
				dispatch_async(processingQueue, ^{
					this->runSegmentation(poolBuffer, ql);
				});
			}
		}
	}

	// 4. Output the cached mask
	if (!hasCachedMask.load()) return;

	std::lock_guard<std::mutex> lock(maskMutex);

	size_t maskW = cachedMaskW;
	size_t maskH = cachedMaskH;
	uint8_t* maskData = cachedMaskData.data();

	// Output dimensions: native mask size or input size
	size_t outW = (nativeRes == 1) ? maskW : width;
	size_t outH = (nativeRes == 1) ? maskH : height;

	bool sameSize = (maskW == outW && maskH == outH);

	uint32_t fpScaleX = 0, fpScaleY = 0;
	if (!sameSize) {
		fpScaleX = (uint32_t)((maskW << 16) / outW);
		fpScaleY = (uint32_t)((maskH << 16) / outH);
	}

	// --- OUTPUT MODE: MASK ONLY ---
	if (outputModeIndex == 1)
	{
		uint64_t outSize = outW * outH * 1;
		TD::OP_SmartRef<TD::TOP_Buffer> outBuffer = myContext->createOutputBuffer(outSize, TD::TOP_BufferFlags::None, nullptr);
		uint8_t* outData = (uint8_t*)outBuffer->data;

		if (sameSize) {
			for (size_t y = 0; y < outH; ++y) {
				uint8_t* maskRow = maskData + (y * maskW);
				uint8_t* outRow = outData + (y * outW);
				for (size_t x = 0; x < outW; ++x) {
					outRow[x] = (maskRow[x] * opacityInt) >> 8;
				}
			}
		} else {
			for (size_t y = 0; y < outH; ++y)
			{
				uint8_t* outRow = outData + (y * outW);

				uint32_t fpY = y * fpScaleY;
				size_t y0 = fpY >> 16;
				size_t y1 = (y0 < maskH - 1) ? y0 + 1 : y0;
				uint32_t wy = (fpY & 0xFFFF) >> 8;

				uint8_t* row0 = maskData + (y0 * maskW);
				uint8_t* row1 = maskData + (y1 * maskW);

				uint32_t currentFpX = 0;
				for (size_t x = 0; x < outW; ++x)
				{
					size_t x0 = currentFpX >> 16;
					size_t x1 = (x0 < maskW - 1) ? x0 + 1 : x0;
					uint32_t wx = (currentFpX & 0xFFFF) >> 8;

					uint32_t v00 = row0[x0];
					uint32_t v01 = row0[x1];
					uint32_t v10 = row1[x0];
					uint32_t v11 = row1[x1];

					uint32_t top = (v00 * (256 - wx) + v01 * wx) >> 8;
					uint32_t bot = (v10 * (256 - wx) + v11 * wx) >> 8;
					uint32_t val = (top * (256 - wy) + bot * wy) >> 8;

					outRow[x] = (val * opacityInt) >> 8;
					currentFpX += fpScaleX;
				}
			}
		}

		TD::TOP_UploadInfo uploadInfo;
		uploadInfo.textureDesc.width = (uint32_t)outW;
		uploadInfo.textureDesc.height = (uint32_t)outH;
		uploadInfo.textureDesc.texDim = TD::OP_TexDim::e2D;
		uploadInfo.textureDesc.pixelFormat = TD::OP_PixelFormat::A8Fixed;
		uploadInfo.firstPixel = TD::TOP_FirstPixel::TopLeft;
		output->uploadBuffer(&outBuffer, uploadInfo, nullptr);
	}
	// --- OUTPUT MODE: COMPOSITED ---
	else
	{
		uint64_t outSize = outW * outH * 4;
		TD::OP_SmartRef<TD::TOP_Buffer> outBuffer = myContext->createOutputBuffer(outSize, TD::TOP_BufferFlags::None, nullptr);
		uint32_t* outData = (uint32_t*)outBuffer->data;
		uint32_t white = 0x00FFFFFF;

		if (sameSize) {
			for (size_t y = 0; y < outH; ++y) {
				uint8_t* maskRow = maskData + (y * maskW);
				uint32_t* outRow = outData + (y * outW);
				for (size_t x = 0; x < outW; ++x) {
					uint32_t a = (maskRow[x] * opacityInt) >> 8;
					outRow[x] = (a << 24) | white;
				}
			}
		} else {
			for (size_t y = 0; y < outH; ++y)
			{
				uint32_t* outRow = outData + (y * outW);

				uint32_t fpY = y * fpScaleY;
				size_t y0 = fpY >> 16;
				size_t y1 = (y0 < maskH - 1) ? y0 + 1 : y0;
				uint32_t wy = (fpY & 0xFFFF) >> 8;

				uint8_t* row0 = maskData + (y0 * maskW);
				uint8_t* row1 = maskData + (y1 * maskW);

				uint32_t currentFpX = 0;
				for (size_t x = 0; x < outW; ++x)
				{
					size_t x0 = currentFpX >> 16;
					size_t x1 = (x0 < maskW - 1) ? x0 + 1 : x0;
					uint32_t wx = (currentFpX & 0xFFFF) >> 8;

					uint32_t v00 = row0[x0];
					uint32_t v01 = row0[x1];
					uint32_t v10 = row1[x0];
					uint32_t v11 = row1[x1];

					uint32_t top = (v00 * (256 - wx) + v01 * wx) >> 8;
					uint32_t bot = (v10 * (256 - wx) + v11 * wx) >> 8;
					uint32_t val = (top * (256 - wy) + bot * wy) >> 8;

					uint32_t a = (val * opacityInt) >> 8;
					outRow[x] = (a << 24) | white;

					currentFpX += fpScaleX;
				}
			}
		}

		TD::TOP_UploadInfo uploadInfo;
		uploadInfo.textureDesc.width = (uint32_t)outW;
		uploadInfo.textureDesc.height = (uint32_t)outH;
		uploadInfo.textureDesc.texDim = TD::OP_TexDim::e2D;
		uploadInfo.textureDesc.pixelFormat = TD::OP_PixelFormat::BGRA8Fixed;
		uploadInfo.firstPixel = TD::TOP_FirstPixel::TopLeft;
		output->uploadBuffer(&outBuffer, uploadInfo, nullptr);
	}
}
