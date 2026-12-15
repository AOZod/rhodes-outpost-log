class_name PixelArtGenerator
extends RefCounted
## 程序化生成原创像素占位图形（仅开发期占位，非最终美术资源）。
##
## 全部图形由代码逐像素绘制，不引用任何外部图片资源。
## 使用固定随机种子，保证每次运行生成结果一致（避免画面闪烁）。

## 干员占位小人调色板。
const _PALETTE: Dictionary = {
	"0": Color("141820"), # 深色轮廓
	"1": Color("5c7156"), # 头发（灰绿）
	"2": Color("e6c9a8"), # 皮肤
	"3": Color("333b46"), # 制服主体
	"4": Color("45505f"), # 制服亮部
	"5": Color("7ea49a"), # 领巾装饰
	"6": Color("3d4450"), # 下装
	"7": Color("22262e"), # 靴子
}

## 干员占位小人像素图案（12 宽 x 16 高）。
## 字符含义见 _PALETTE；"." 为透明。
const _OPERATOR_PATTERN: PackedStringArray = [
	"...000000...",
	"..01111110..",
	".0111111110.",
	".0111111110.",
	".0122222210.",
	".0120220210.",
	"..01222210..",
	".0333553330.",
	".0433333340.",
	"043333333340",
	"243333333342",
	".0333333330.",
	"..0660660...",
	"..0660660...",
	"..0770770...",
	"..0000000...",
]


## 生成干员占位精灵纹理（12x16）。
static func make_operator_texture() -> Texture2D:
	var width: int = _OPERATOR_PATTERN[0].length()
	var height: int = _OPERATOR_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _OPERATOR_PATTERN.size():
		var line: String = _OPERATOR_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _PALETTE.has(code):
				img.set_pixel(col_index, row_index, _PALETTE[code])
	return ImageTexture.create_from_image(img)


## 生成可平铺的暗色工业风地砖纹理（32x32）。
## 16px 间距网格线 + 确定性噪点 + 8px 间距铆钉点。
static func make_ground_texture() -> Texture2D:
	var tile_size: int = 32
	var img := Image.create(tile_size, tile_size, false, Image.FORMAT_RGBA8)
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261117
	for y: int in tile_size:
		for x: int in tile_size:
			var color := Color("2a2e35")
			if x % 16 == 0 or y % 16 == 0:
				color = Color("22262c")
			elif rng.randf() < 0.05:
				color = Color("2f343c")
			img.set_pixel(x, y, color)
	for y: int in range(4, tile_size, 8):
		for x: int in range(4, tile_size, 8):
			img.set_pixel(x, y, Color("3c4450"))
	return ImageTexture.create_from_image(img)


## 源石虫占位调色板（暗紫黑躯体 + 亮紫源石晶体，与玩家的绿发制服色系明显区分）。
const _SLUG_PALETTE: Dictionary = {
	"0": Color("191323"), # 深色轮廓
	"1": Color("3a2f45"), # 躯体
	"2": Color("5a4a6e"), # 躯体亮部
	"3": Color("8a6fae"), # 背部源石晶体
	"4": Color("241d31"), # 足/触角
}

## 源石虫占位像素图案（12 宽 x 10 高）。
## 字符含义见 _SLUG_PALETTE；"." 为透明。
const _SLUG_PATTERN: PackedStringArray = [
	".....33.....",
	"...033330...",
	"..03322330..",
	".0112112110.",
	"011121112110",
	"011111111110",
	".0111111110.",
	"..01111110..",
	"..04.04.04..",
	"..0..0..0...",
]


## 生成源石虫占位精灵纹理（12x10）。
static func make_slug_texture() -> Texture2D:
	var width: int = _SLUG_PATTERN[0].length()
	var height: int = _SLUG_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _SLUG_PATTERN.size():
		var line: String = _SLUG_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _SLUG_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _SLUG_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 重甲源石虫（精英）占位调色板：暗红装甲躯体 + 亮橙源石晶体，
## 与普通源石虫的暗紫躯体、亮紫晶体形成明显色系区分（P2-D2）。
const _ELITE_SLUG_PALETTE: Dictionary = {
	"0": Color("200d0d"), # 深红黑轮廓
	"1": Color("5a2a2a"), # 装甲躯体
	"2": Color("7d3d33"), # 装甲板亮部/板缝
	"3": Color("d96a3a"), # 背部源石晶体（亮橙）
	"4": Color("2b1616"), # 足/触角
}

## 重甲源石虫占位像素图案（16 宽 x 13 高，约普通源石虫 1.3 倍体型）。
## 背部三条装甲板纹（"2" 分隔的装甲段）+ 顶部大块源石晶体。
## 字符含义见 _ELITE_SLUG_PALETTE；"." 为透明。
const _ELITE_SLUG_PATTERN: PackedStringArray = [
	"......3333......",
	"...0033223300...",
	"..003222222300..",
	".00321111112300.",
	"0332112112112330",
	"0322112112112230",
	"0321111111111230",
	"0321111111111230",
	".03111111111130.",
	"..031111111110..",
	"..041111111040..",
	"...04..04..04...",
	"....0..0..0..0..",
]


## 生成重甲源石虫（精英）占位精灵纹理（16x13）。
static func make_elite_slug_texture() -> Texture2D:
	var width: int = _ELITE_SLUG_PATTERN[0].length()
	var height: int = _ELITE_SLUG_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _ELITE_SLUG_PATTERN.size():
		var line: String = _ELITE_SLUG_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _ELITE_SLUG_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _ELITE_SLUG_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 快速型源石虫占位调色板（P2-E1）：蓝青躯体 + 亮青绿源石晶体，
## 与普通源石虫（暗紫）、重甲源石虫（暗红）形成第三色系区分；
## 亮青在暗色地砖上高识别（快速型视觉定位：轻巧 + 高速）。
const _FAST_SLUG_PALETTE: Dictionary = {
	"0": Color("0d2226"), # 深青黑轮廓
	"1": Color("1e5560"), # 躯体（蓝青）
	"2": Color("2f7d8c"), # 躯体亮部
	"3": Color("41e0d0"), # 背部源石晶体（亮青绿）
	"4": Color("0a1a1e"), # 足/触角
}

## 快速型源石虫占位像素图案（10 宽 x 9 高，比普通源石虫 12x10 更瘦长，
## 无装甲厚重感；两条 slender 足。字符含义见 _FAST_SLUG_PALETTE；"." 为透明）。
const _FAST_SLUG_PATTERN: PackedStringArray = [
	"....33....",
	"..033330..",
	".03322330.",
	"0112112110",
	"0111111110",
	".01111110.",
	"..011110..",
	"..04.04...",
	"..0..0....",
]


## 生成快速型源石虫占位精灵纹理（10x9，P2-E1）。
static func make_fast_slug_texture() -> Texture2D:
	var width: int = _FAST_SLUG_PATTERN[0].length()
	var height: int = _FAST_SLUG_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _FAST_SLUG_PATTERN.size():
		var line: String = _FAST_SLUG_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _FAST_SLUG_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _FAST_SLUG_PALETTE[code])
	return ImageTexture.create_from_image(img)

# 结晶喷射源石虫（P2-E2 普通远程敌人）占位纹理：躯体暗紫、背部大块
# 紫蓝/青蓝结晶体（区别于普通虫小紫斑、快速虫亮青绿晶体、精英暗红装甲）。
const _RANGED_SLUG_PALETTE: Dictionary = {
	"0": Color("1a1030"), # 深紫黑轮廓
	"1": Color("3d2f6b"), # 躯体（暗紫）
	"2": Color("55449b"), # 躯体亮部
	"3": Color("7f7fe8"), # 背部源石结晶（紫蓝）
	"4": Color("63d8e8"), # 结晶高光（青蓝）
	"5": Color("140c26"), # 足/触角
}

## 结晶喷射源石虫占位像素图案（12x10，与普通源石虫同尺寸但背部结晶
## 占比更大且颜色为紫蓝/青蓝双色调；口部朝右张开的喷射姿态。
## 字符含义见 _RANGED_SLUG_PALETTE；"." 为透明）。
const _RANGED_SLUG_PATTERN: PackedStringArray = [
	"....34......",
	"...34433....",
	"..03333430..",
	".0333333320.",
	"01133322211.",
	"011222222110",
	"011211211110",
	".0111111110.",
	"..0111100...",
	"..05..05....",
]


## 生成结晶喷射源石虫占位精灵纹理（12x10，P2-E2）。
static func make_ranged_slug_texture() -> Texture2D:
	var width: int = _RANGED_SLUG_PATTERN[0].length()
	var height: int = _RANGED_SLUG_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _RANGED_SLUG_PATTERN.size():
		var line: String = _RANGED_SLUG_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _RANGED_SLUG_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _RANGED_SLUG_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 近战挥击特效占位调色板（淡黄白光弧）。
const _SLASH_PALETTE: Dictionary = {
	"A": Color(1.0, 1.0, 0.85, 1.0), # 弧线亮部
	"B": Color(0.95, 0.95, 0.75, 0.6), # 弧线渐隐尾
}

## 近战挥击特效像素图案（7 宽 x 7 高，右上到左下的弧形挥击轨迹）。
## 字符含义见 _SLASH_PALETTE；"." 为透明。
const _SLASH_PATTERN: PackedStringArray = [
	"...AA..",
	"..AAB..",
	".AAB...",
	".AB....",
	"AB.....",
	"B......",
	".......",
]


## 经验晶体占位调色板（亮青色系，与紫色源石虫、绿发干员色系明显区分）。
const _ORB_PALETTE: Dictionary = {
	"A": Color("16414e"), # 深青轮廓
	"B": Color("4ad1e6"), # 亮青主体
	"C": Color(0.88, 1.0, 1.0), # 中心高光
}

## 经验晶体占位像素图案（7 宽 x 7 高，菱形晶体）。
## 字符含义见 _ORB_PALETTE；"." 为透明。
const _ORB_PATTERN: PackedStringArray = [
	"...A...",
	"..ABA..",
	".ABCBA.",
	"..ABA..",
	"...A...",
	".......",
	".......",
]


## 生成经验晶体占位纹理（7x7）。
static func make_experience_orb_texture() -> Texture2D:
	var width: int = _ORB_PATTERN[0].length()
	var height: int = _ORB_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _ORB_PATTERN.size():
		var line: String = _ORB_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _ORB_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _ORB_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 长枪占位调色板（钢灰枪杆 + 亮白枪尖，与青色经验晶体、紫色源石虫明显区分）。
const _SPEAR_PALETTE: Dictionary = {
	"S": Color("5d6b80"), # 枪杆
	"B": Color("c3d0e2"), # 枪头亮部
	"C": Color("eef4ff"), # 枪尖高光
}

## 长枪占位像素图案（12 宽 x 3 高，枪尖朝右；旋转 Aim 节点即指向任意方向）。
## 字符含义见 _SPEAR_PALETTE；"." 为透明。
const _SPEAR_PATTERN: PackedStringArray = [
	"...........C",
	"SSSSSSSSSBBC",
	"...........C",
]


## 生成长枪占位纹理（12x3，芬的近战突刺表现用）。
static func make_spear_texture() -> Texture2D:
	var width: int = _SPEAR_PATTERN[0].length()
	var height: int = _SPEAR_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _SPEAR_PATTERN.size():
		var line: String = _SPEAR_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _SPEAR_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _SPEAR_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 生成近战挥击特效纹理（7x7）。
static func make_slash_texture() -> Texture2D:
	var width: int = _SLASH_PATTERN[0].length()
	var height: int = _SLASH_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _SLASH_PATTERN.size():
		var line: String = _SLASH_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _SLASH_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _SLASH_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 临时支援干员原型占位调色板（青蓝制服 + 金色通讯徽记，
## 与芬的灰绿制服、源石虫的暗紫躯体明显区分；P2-D4 部署原型）。
const _SUPPORT_PALETTE: Dictionary = {
	"0": Color("101820"), # 深色轮廓
	"1": Color("3d6e7e"), # 头发（青蓝）
	"2": Color("e6c9a8"), # 皮肤
	"3": Color("2c4a5c"), # 制服主体（青蓝）
	"4": Color("3d6378"), # 制服亮部
	"5": Color("d9b44a"), # 肩部通讯徽记（金）
	"6": Color("22303c"), # 下装
	"7": Color("1a2029"), # 靴子
}

## 临时支援干员像素图案（12 宽 x 16 高，与芬同模板、换色系 + 肩部徽记）。
## 字符含义见 _SUPPORT_PALETTE；"." 为透明。
const _SUPPORT_PATTERN: PackedStringArray = [
	"...000000...",
	"..01111110..",
	".0111111110.",
	".0111111110.",
	".0122222210.",
	".0120220210.",
	"..01222210..",
	".0355333330.",
	".0433333340.",
	"043333333340",
	"243333333342",
	".0333333330.",
	"..0660660...",
	"..0660660...",
	"..0770770...",
	"..0000000...",
]


## 生成临时支援干员占位纹理（12x16，部署系统可视化原型用）。
static func make_support_operator_texture() -> Texture2D:
	var width: int = _SUPPORT_PATTERN[0].length()
	var height: int = _SUPPORT_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _SUPPORT_PATTERN.size():
		var line: String = _SUPPORT_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _SUPPORT_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _SUPPORT_PALETTE[code])
	return ImageTexture.create_from_image(img)


## 远程支援干员占位调色板（P2-D6）：紫红术师袍 + 白银瞄准镜徽记，
## 与前线支援干员的青蓝制服、源石虫的暗紫躯体明显区分。
const _RANGED_PALETTE: Dictionary = {
	"0": Color("14101e"), # 深色轮廓
	"1": Color("8e5a9e"), # 头发（紫红）
	"2": Color("e6c9a8"), # 皮肤
	"3": Color("5c3a6e"), # 袍主体（紫红）
	"4": Color("7a4f8e"), # 袍亮部
	"5": Color("c9d4e8"), # 肩部瞄准镜徽记（银）
	"6": Color("2e2440"), # 下摆
	"7": Color("1e1830"), # 靴子
}

## 远程支援干员像素图案（12 宽 x 16 高，与前线单位同模板、
## 换紫红色系 + 银色徽记；远程定位用色弱遮挡特性——低明度易识别）。
## 字符含义见 _RANGED_PALETTE；"." 为透明。
const _RANGED_PATTERN: PackedStringArray = [
	"...000000...",
	"..01111110..",
	".0111111110.",
	".0111111110.",
	".0122222210.",
	".0120220210.",
	"..01222210..",
	".0355333330.",
	".0433333340.",
	"043333333340",
	"243333333342",
	".0333333330.",
	"..0660660...",
	"..0660660...",
	"..0770770...",
	"..0000000...",
]


## 生成远程支援干员占位纹理（12x16，P2-D6 部署系统远程单位）。
static func make_ranged_operator_texture() -> Texture2D:
	var width: int = _RANGED_PATTERN[0].length()
	var height: int = _RANGED_PATTERN.size()
	var img := Image.create(width, height, false, Image.FORMAT_RGBA8)
	img.fill(Color.TRANSPARENT)
	for row_index: int in _RANGED_PATTERN.size():
		var line: String = _RANGED_PATTERN[row_index]
		for col_index: int in line.length():
			var code: String = line[col_index]
			if _RANGED_PALETTE.has(code):
				img.set_pixel(col_index, row_index, _RANGED_PALETTE[code])
	return ImageTexture.create_from_image(img)
