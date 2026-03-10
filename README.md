# Apple Vision Mask for TouchDesigner

A high-performance C++ TOP plugin for TouchDesigner that utilizes Apple's native Vision framework (`VNGeneratePersonSegmentationRequest`) to perform real-time person segmentation and background removal. This plugin is designed for macOS, specifically leveraging Apple Silicon for hardware-accelerated inference.

## Features

*   **Asynchronous Inference:** Processing runs on a background serial queue, preventing TouchDesigner frame drops during segmentation even at high quality levels.
*   **Real-time Person Segmentation:** Uses Apple's Vision framework for robust detection.
*   **High-Quality Resizing:** Uses bilinear interpolation to upscale the segmentation mask to match the input resolution for smoother edges.
*   **Adjustable Quality:** Choose between 'Accurate', 'Balanced', or 'Fast' modes to trade off between precision and performance.
*   **Output Modes:**
    *   **Composited:** Returns the subject as a white silhouette against a transparent background.
    *   **Mask Only:** Returns the alpha mask directly.
*   **Frame Skipping:** Optimized processing that can skip frames to reduce system load while maintaining UI responsiveness.

## Requirements

*   **Operating System:** macOS (optimized for Apple Silicon / arm64).
*   **Software:** TouchDesigner (Commercial or Pro / Non-Commercial might work if C++ TOPs are supported in your version).
*   **Hardware:** Apple Silicon (M1/M2/M3) recommended for best performance.

## Building the Plugin

1.  Open a terminal and navigate to the project root directory.
2.  Create a build directory:
    ```bash
    mkdir build
    cd build
    ```
3.  Generate the build files using CMake:
    ```bash
    cmake ..
    ```
4.  Compile the plugin:
    ```bash
    make
    ```
5.  The resulting `AppleVisionMask.plugin` will be created in the `build` directory.

## Installation & Unquarantining

Since this is a custom unsigned plugin, macOS will likely quarantine it, preventing it from loading in TouchDesigner. You **must** remove the quarantine attribute before use.

1.  Locate the `AppleVisionMask.plugin` file (either downloaded or built).
2.  Open Terminal.
3.  Run the following command:

    ```bash
    sudo xattr -d com.apple.quarantine /path/to/AppleVisionMask.plugin
    ```

## Parameters

*   **Opacity:** Controls the alpha transparency of the output.
*   **Output Mode:**
    *   *Composited:* Outputs a white cutout silhouette.
    *   *Mask Only:* Outputs just the 8-bit alpha channel.
*   **Vision Quality:**
    *   *Accurate:* Best edge detection, higher GPU/Neural Engine usage.
    *   *Balanced:* Good trade-off (Default).
    *   *Fast:* Lowest latency, slightly rougher edges.
*   **Process Every N Frames:** Skips segmentation updates to save resources (e.g., set to 2 to process at 30fps while TD runs at 60fps).
*   **Output Resolution:**
    *   *Match Input Resolution:* Smooth bilinear upscaling to match your input TOP resolution.
    *   *Native Mask Resolution:* Faster output at the internal model resolution (bypasses resizing).

## License

MIT License
