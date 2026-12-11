--!strict
-- ZOOM LiveTrak L6max — Builtin Luau Surface Script (docs/spec/03-gear-surface-kdl.md)
--
-- 同梱または ~/Library/Application Support/tech.anycreative.lnx-server/surfaces/l6max.kdl を
-- spec バリデーション付きの `kdl.surface(...)` で読み込み、UI スキーマと双方向 MIDI 変換を定義する。
-- ユーザーが surfaces/l6max.luau や l6max.kdl を編集・保存すると lnx-server が無停止でホットリロードし、
-- iPhone / iPad / Mac の操作 UI と @Generable 音声 Agent の認識対象に即座に反映される。

local spec = kdl.surface(SURFACE_KDL)

return {
	surface = spec,

	-- カスタム MIDI 送出フック（nil を返した control は spec の cc / program-change / note と taper で標準変換）
	encode = function(control_id: string, next_val: number, prev_val: number, _all: { [string]: number })
		-- Volume / Master フェーダーはクリックノイズ防止のため最大 6 ステップのなめらかランプ列を送出
		if string.find(control_id, "%.volume$") ~= nil then
			local ch = spec.midi_channel
			local status = 0xB0 + (ch - 1)
			local cc = spec.cc_by_id[control_id]
			if cc ~= nil then
				local from_cc = taper.l6_db_to_cc(prev_val)
				local to_cc = taper.l6_db_to_cc(next_val)
				local steps = taper.ramp_ccs(from_cc, to_cc, 6)
				local frames = {}
				for i, v in ipairs(steps) do
					frames[i] = { status, cc, v }
				end
				return frames
			end
		end
		return nil
	end,

	-- 実機からの MIDI 入力カスタムフック（nil を返した場合は spec の標準デコードで values を逆算同期）
	on_midi = function(_bytes: { number }, _all: { [string]: number })
		return nil
	end,
}
