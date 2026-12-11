
#define CLIENT_ONLY

#include "GhostBlocksCommon.as"

void onInit(CRules@ this)
{
	AddGhostBlockScript();
}

void onRestart(CRules@ this)
{
	AddGhostBlockScript();
}

void AddGhostBlockScript()
{
	CMap@ map = getMap();
	if (!isClient() || map is null || map.hasScript("GhostBlocks.as")) return;
	map.AddScript("GhostBlocks.as");
}

void onBlobCreated(CRules@ this, CBlob@ blob)
{
	print("onBlobCreated");
	CMap@ map = getMap();
	if (map is null) return;
	DeleteGhostBlockTilePos(map.getTileSpacePosition(blob.getPosition()), 0, blob);
}

void onRender(CMap@ this)
{
	if (!isClient()) return;
	RenderGhostBlocks(this);
}

void onSetTile(CMap@ this, u32 index, TileType newtile, TileType oldtile)
{
	print("onSetTile");
	DeleteGhostBlockTilePos(this.getTileSpacePosition(index), newtile, null);
}