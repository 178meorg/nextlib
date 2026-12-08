//! Flattens a Dolby Vision RPU into the float layout consumed by the Kotlin
//! `DoviRpuParser` and the GPU reshaping shader. Keep `LAYOUT_VERSION` and the
//! offsets below in sync with `DoviRpuParser.kt`.

use std::panic::{catch_unwind, AssertUnwindSafe};

use dolby_vision::rpu::dovi_rpu::DoviRpu;
use dolby_vision::rpu::extension_metadata::blocks::ExtMetadataBlock;
use dolby_vision::rpu::rpu_data_mapping::DoviMappingMethod;

const LAYOUT_VERSION: f32 = 1.0;
const MAX_PIVOTS: usize = 9;
const MAX_PIECES: usize = MAX_PIVOTS - 1;
const MMR_COEFFS: usize = 7;
const PIECE_STRIDE: usize = 3 + 3 * MMR_COEFFS; // method, order, constant, coeffs
const COMPONENT_STRIDE: usize = 1 + MAX_PIVOTS + MAX_PIECES * PIECE_STRIDE;
const HEADER_SIZE: usize = 32;
pub const OUTPUT_SIZE: usize = HEADER_SIZE + 3 * COMPONENT_STRIDE;

const FLAG_MAPPING: u32 = 1;
const FLAG_COLOR: u32 = 2;
const FLAG_L1: u32 = 4;

const OK: i32 = 0;
const ERR_ARGS: i32 = -1;
const ERR_PARSE: i32 = -2;
const ERR_UNSUPPORTED: i32 = -3;
const ERR_PANIC: i32 = -4;

/// Parses one UNSPEC62 NAL unit (starting at the 2-byte NAL header, without
/// start code) and writes the flattened parameters into `out`.
///
/// # Safety
/// `data` must point to `len` readable bytes and `out` to `out_len` writable floats.
#[no_mangle]
pub unsafe extern "C" fn lzc_dovi_parse_nalu(
    data: *const u8,
    len: usize,
    out: *mut f32,
    out_len: usize,
) -> i32 {
    if data.is_null() || out.is_null() || len < 3 || out_len < OUTPUT_SIZE {
        return ERR_ARGS;
    }
    let input = std::slice::from_raw_parts(data, len);
    let output = std::slice::from_raw_parts_mut(out, OUTPUT_SIZE);
    catch_unwind(AssertUnwindSafe(|| parse_into(input, output))).unwrap_or(ERR_PANIC)
}

#[no_mangle]
pub extern "C" fn lzc_dovi_output_size() -> usize {
    OUTPUT_SIZE
}

fn parse_into(input: &[u8], out: &mut [f32]) -> i32 {
    let rpu = match DoviRpu::parse_unspec62_nalu(input) {
        Ok(rpu) => rpu,
        Err(_) => return ERR_PARSE,
    };
    out.fill(0.0);
    let header = &rpu.header;
    if header.coefficient_data_type != 0 {
        return ERR_UNSUPPORTED;
    }
    let mut flags = 0u32;
    out[0] = LAYOUT_VERSION;
    out[2] = rpu.dovi_profile as f32;
    out[3] = if header.bl_video_full_range_flag { 1.0 } else { 0.0 };

    if let Some(dm) = &rpu.vdr_dm_data {
        flags |= FLAG_COLOR;
        let ycc = [
            dm.ycc_to_rgb_coef0, dm.ycc_to_rgb_coef1, dm.ycc_to_rgb_coef2,
            dm.ycc_to_rgb_coef3, dm.ycc_to_rgb_coef4, dm.ycc_to_rgb_coef5,
            dm.ycc_to_rgb_coef6, dm.ycc_to_rgb_coef7, dm.ycc_to_rgb_coef8,
        ];
        let lms = [
            dm.rgb_to_lms_coef0, dm.rgb_to_lms_coef1, dm.rgb_to_lms_coef2,
            dm.rgb_to_lms_coef3, dm.rgb_to_lms_coef4, dm.rgb_to_lms_coef5,
            dm.rgb_to_lms_coef6, dm.rgb_to_lms_coef7, dm.rgb_to_lms_coef8,
        ];
        for i in 0..9 {
            out[4 + i] = ycc[i] as f32 / 8192.0;
            out[16 + i] = lms[i] as f32 / 16384.0;
        }
        let offsets = [dm.ycc_to_rgb_offset0, dm.ycc_to_rgb_offset1, dm.ycc_to_rgb_offset2];
        for i in 0..3 {
            out[13 + i] = (offsets[i] as f64 / (1u64 << 28) as f64) as f32;
        }
        out[25] = dm.source_min_pq as f32 / 4095.0;
        out[26] = dm.source_max_pq as f32 / 4095.0;
        if let Some(ExtMetadataBlock::Level1(l1)) = dm.get_block(1) {
            flags |= FLAG_L1;
            out[27] = l1.min_pq as f32 / 4095.0;
            out[28] = l1.max_pq as f32 / 4095.0;
            out[29] = l1.avg_pq as f32 / 4095.0;
        }
    }

    if let Some(mapping) = &rpu.rpu_data_mapping {
        let bl_max = ((1u64 << (header.bl_bit_depth_minus8 + 8)) - 1) as f32;
        let denom = (1u64 << header.coefficient_log2_denom) as f64;
        let coef = |int: i64, frac: u64| (int as f64 + frac as f64 / denom) as f32;
        for (c, curve) in mapping.curves.iter().enumerate() {
            let base = HEADER_SIZE + c * COMPONENT_STRIDE;
            let pivots = curve.pivots.len();
            if !(2..=MAX_PIVOTS).contains(&pivots) {
                return ERR_UNSUPPORTED;
            }
            out[base] = pivots as f32;
            let mut acc = 0u32;
            for (i, p) in curve.pivots.iter().enumerate() {
                acc += *p as u32;
                out[base + 1 + i] = acc as f32 / bl_max;
            }
            let pieces_base = base + 1 + MAX_PIVOTS;
            let (mut poly_i, mut mmr_i) = (0usize, 0usize);
            for piece in 0..pivots - 1 {
                let p = pieces_base + piece * PIECE_STRIDE;
                // The crate keeps one method per component; pieces are stored per method.
                let method = if curve.mmr.as_ref().is_some_and(|m| mmr_i < m.mmr_order_minus1.len())
                    && curve.polynomial.as_ref().map_or(true, |pc| poly_i >= pc.poly_coef.len())
                {
                    DoviMappingMethod::MMR
                } else {
                    DoviMappingMethod::Polynomial
                };
                match method {
                    DoviMappingMethod::Polynomial => {
                        let Some(pc) = curve.polynomial.as_ref() else { return ERR_UNSUPPORTED };
                        let (Some(ints), Some(fracs)) = (pc.poly_coef_int.get(poly_i), pc.poly_coef.get(poly_i)) else {
                            return ERR_UNSUPPORTED;
                        };
                        out[p] = 0.0;
                        out[p + 1] = pc.poly_order_minus1[poly_i] as f32 + 1.0;
                        for k in 0..fracs.len().min(3) {
                            out[p + 3 + k] = coef(ints[k], fracs[k]);
                        }
                        poly_i += 1;
                    }
                    _ => {
                        let Some(mc) = curve.mmr.as_ref() else { return ERR_UNSUPPORTED };
                        let order = mc.mmr_order_minus1[mmr_i] as usize + 1;
                        out[p] = 1.0;
                        out[p + 1] = order as f32;
                        out[p + 2] = coef(mc.mmr_constant_int[mmr_i], mc.mmr_constant[mmr_i]);
                        for j in 0..order.min(3) {
                            for k in 0..MMR_COEFFS {
                                out[p + 3 + j * MMR_COEFFS + k] =
                                    coef(mc.mmr_coef_int[mmr_i][j][k], mc.mmr_coef[mmr_i][j][k]);
                            }
                        }
                        mmr_i += 1;
                    }
                }
            }
        }
        flags |= FLAG_MAPPING;
    }
    out[1] = flags as f32;
    OK
}

#[cfg(test)]
mod tests {
    use super::*;
    use dolby_vision::rpu::generate::GenerateConfig;

    fn p5_nalu() -> Vec<u8> {
        let config = GenerateConfig { length: 1, ..Default::default() };
        DoviRpu::profile5_config(&config).unwrap().write_hevc_unspec62_nalu().unwrap()
    }

    #[test]
    fn parses_generated_profile5_rpu() {
        let nalu = p5_nalu();
        let mut out = vec![0f32; OUTPUT_SIZE];
        let rc = unsafe { lzc_dovi_parse_nalu(nalu.as_ptr(), nalu.len(), out.as_mut_ptr(), out.len()) };
        assert_eq!(rc, OK);
        assert_eq!(out[0], LAYOUT_VERSION);
        assert_eq!(out[1] as u32 & (FLAG_MAPPING | FLAG_COLOR), FLAG_MAPPING | FLAG_COLOR);
        assert_eq!(out[2], 5.0);
        // Identity luma reshaping: pivots span [0, 1], first piece is s -> s.
        let luma = HEADER_SIZE;
        let pivots = out[luma] as usize;
        assert!(pivots >= 2);
        assert_eq!(out[luma + 1], 0.0);
        assert!((out[luma + pivots] - 1.0).abs() < 1e-6);
        let piece = luma + 1 + MAX_PIVOTS;
        assert_eq!(out[piece], 0.0);
        assert!(out[piece + 3].abs() < 1e-6);
        assert!((out[piece + 4] - 1.0).abs() < 1e-6);
    }

    #[test]
    fn rejects_garbage_without_panicking() {
        let data = [0x7C, 0x01, 0xFF, 0x00, 0x12];
        let mut out = vec![0f32; OUTPUT_SIZE];
        let rc = unsafe { lzc_dovi_parse_nalu(data.as_ptr(), data.len(), out.as_mut_ptr(), out.len()) };
        assert!(rc < 0);
        let rc = unsafe { lzc_dovi_parse_nalu(data.as_ptr(), data.len(), out.as_mut_ptr(), 3) };
        assert_eq!(rc, ERR_ARGS);
    }
}
