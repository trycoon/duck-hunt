"""Simple laser detection on a black background."""
from dataclasses import dataclass
import logging
import cv2
import numpy as np

@dataclass(frozen=True)
class LaserDetection:
    x: float  # 0.0 to 1.0
    y: float  # 0.0 to 1.0
    brightness: int  # Red channel value (0-255)


def _frame_dimensions(frame):
    if frame.ndim != 3 or frame.shape[2] != 3 or frame.shape[0] < 2 or frame.shape[1] < 2:
        logging.warning("Invalid camera frame shape for laser detection: %s", frame.shape)
        return None
    return frame.shape[:2]


def find_laser_dot(frame):
    """Find red laser dot on pure black background.
    
    Args:
        frame: BGR image (uint8)
    
    Returns:
        LaserDetection with normalized coordinates (0-1) or None if not found.
    """
    dimensions = _frame_dimensions(frame)
    if dimensions is None:
        return None
    frame_height, frame_width = dimensions
    
    # Extract color channels (BGR format)
    b, g, r = frame[:,:,0], frame[:,:,1], frame[:,:,2]
    
    # Laser dot detection: Red channel high, Green and Blue low
    # Thresholds tuned for pure black background + red laser
    red_mask = (r > 150) & (g < 80) & (b < 80)
    
    if not np.any(red_mask):
        return None
    
    # Find brightest red pixel (most likely laser dot center)
    r_filtered = r.astype(np.int32)
    r_filtered[~red_mask] = 0
    
    brightness = int(np.max(r_filtered))
    y, x = np.unravel_index(np.argmax(r_filtered), r_filtered.shape)
    
    # Normalize to 0-1 range
    norm_x = float(x) / (frame_width - 1)
    norm_y = float(y) / (frame_height - 1)
    
    return LaserDetection(norm_x, norm_y, brightness)


def find_laser_cluster(frame, min_cluster_size=2):
    """Find laser dot as a cluster of red pixels (more robust).
    
    Returns the centroid of the brightest red cluster.
    
    Args:
        frame: BGR image (uint8)
        min_cluster_size: Minimum pixels to consider a laser dot
    
    Returns:
        LaserDetection or None if not found.
    """
    dimensions = _frame_dimensions(frame)
    if dimensions is None:
        return None
    frame_height, frame_width = dimensions
    
    b, g, r = frame[:,:,0], frame[:,:,1], frame[:,:,2]
    
    # Red mask
    red_mask = (r > 150) & (g < 80) & (b < 80)
    
    if not np.any(red_mask):
        return None
    
    count, labels, stats, _ = cv2.connectedComponentsWithStats(red_mask.astype(np.uint8), 8)
    best = None
    best_score = None
    for label in range(1, count):
        x, y, width, height, area = stats[label]
        if not min_cluster_size <= area <= 450 or max(width, height) / min(width, height) > 3.5:
            continue
        component = labels[y:y + height, x:x + width] == label
        weights = np.where(component, r[y:y + height, x:x + width], 0).astype(np.float64)
        total = weights.sum()
        yy, xx = np.indices(weights.shape)
        score = (total / area, area)
        if best_score is None or score > best_score:
            best_score = score
            best = LaserDetection(
                float(x + (xx * weights).sum() / total) / (frame_width - 1),
                float(y + (yy * weights).sum() / total) / (frame_height - 1),
                int(weights.max()),
            )
    return best
