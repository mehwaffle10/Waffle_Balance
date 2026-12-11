// Blob can place blocks on grid

#include "ActivationThrowCommon.as"
#include "PlacementCommon.as";
#include "BuildBlock.as";
#include "CheckSpam.as";
#include "GameplayEventsCommon.as";
#include "Requirements.as"
#include "RunnerTextures.as"
#include "TreeLimitCommon.as"    // Waffle: Trees can be placed on buildings
#include "GhostBlocksCommon.as"  // Waffle: Client side building
#include "BuilderCommon.as"      // Waffle: All classes can place trees
#include "SmoothPositioning.as"  // Waffle: Smooth blob rendering

const string DEFAULT_HANDS_OFFSET_PROP = "default pickup offset";  // Waffle: Cache default hands offset

bool PlaceBlob(CBlob@ this, BuildBlock@ block, Vec2f cursorPos, bool repairing = false, CBlob@ repairBlob = null)
{
	if (block is null) return false;

	// convert aimpos to tileaimpos (on server this time);
	Vec2f pos = this.getPosition();
	Vec2f mouseNorm = cursorPos - pos;
	f32 mouseLen = mouseNorm.Length();
	mouseNorm /= mouseLen;

	// out of range
	if (mouseLen >= getMaxBuildDistance(this)) return false;

	Vec2f tileaimpos;

	if (mouseLen > MAX_BUILD_LENGTH * getMap().tilesize)
	{
		f32 d = MAX_BUILD_LENGTH * getMap().tilesize;
		Vec2f p = pos + Vec2f(d * mouseNorm.x, d * mouseNorm.y);
		tileaimpos = getMap().getTileWorldPosition(getMap().getTileSpacePosition(p));
	}
	else
	{
		tileaimpos = getMap().getTileWorldPosition(getMap().getTileSpacePosition(cursorPos));
	}

	cursorPos = getBottomOfCursor(tileaimpos);

	if (!serverBlobCheck(this, block, cursorPos, repairing, repairBlob)) return false;

	// one day we will reach an ideal world without latency, dumb edge cases and bad netcode
	// that day is not today
	u32 delay = (block.name == "ladder" ? 1 : 2) * getCurrentBuildDelay(this) - 1;  // Waffle: Increase ladder build speed
	SetBuildDelay(this, delay);
	
	CInventory@ inv = this.getInventory();
	CBitStream missing;
	if (!hasRequirements(inv, block.reqs, missing, not block.buildOnGround))
	{
		// blob.server_Die();  // Waffle: Client side building
		this.set_u8("buildblob", 255);
	}

	server_TakeRequirements(inv, block.reqs);

	if (block.name == "seed")
	{
		CBlob@ carried = this.getCarriedBlob();
		if (carried is null) return false;
		if (!this.server_DetachFrom(carried)) return false;
		carried.setPosition(cursorPos);
		if (carried.isSnapToGrid())
		{
			carried.getShape().SetStatic(true);
		}

		CBlob@ new = this.server_PutOutInventory(block.name);
		if (new !is null)
		{
			this.server_Pickup(new);
		}
	}
	else if (repairing && repairBlob !is null)
	{
		repairBlob.server_SetHealth(repairBlob.getInitialHealth());
		// Waffle: Don't replace stone or moss backwall
		CMap@ map = getMap();
		TileType type = map.getTile(cursorPos).type;
		if (block.backgroundTile != 0 && type != CMap::tile_castle_back && !(type >= CMap::tile_castle_back_moss && type <= 231))
		{
			map.server_SetTile(repairBlob.getPosition(), block.backgroundTile);
		}
	}
	else
	{
		CBlob@ newBlob = server_CreateBlob(block.name, this.getTeamNum(), cursorPos);
		newBlob.setAngleDegrees(block.noRotate ? 0 : this.get_u16("build_angle"));
		if (newBlob.isSnapToGrid())
		{
			newBlob.getShape().SetStatic(true);
		}
		if (newBlob.hasTag("has damage owner"))
		{
			newBlob.SetDamageOwnerPlayer(this.getPlayer());
		}
	}

	if (block.name != "spikes")
	{
		DestroyScenary(cursorPos, cursorPos);
	}

	return true;
}

// Returns true if pos is valid
bool serverBlobCheck(CBlob@ blob, BuildBlock@ block, Vec2f cursorPos, bool repairing = false, CBlob@ repairBlob = null)
{
	// Pos check of about 8 tiles, accounts for people with lag
	Vec2f pos = (blob.getPosition() - cursorPos) / 2;

	if (pos.Length() > 30)
		return false;
    
	// Are we still on cooldown?
	if (isBuildDelayed(blob)) 
		return true;

	// Are we trying to place in a bad pos?
	CMap@ map = getMap();
	Tile backtile = map.getTile(cursorPos);

	if (map.isTileBedrock(backtile.type) || map.isTileSolid(backtile.type))
		return false;

	// Make sure we actually have support at our cursor pos
	if (!(block.support > 0 ? map.hasSupportAtPos(cursorPos) : true)) 
		return false;

	// Waffle: Client side building
	if (!hasTileAnchor(map, map.getTileOffsetFromTileSpace(map.getTileSpacePosition(cursorPos))))
		return false;

	// Is the pos currently collapsing?
	if (map.isTileCollapsing(cursorPos))
		return false;

    // Waffle: Trees can be placed on buildings
	// Is our blob not a ladder and are we trying to place it into a no build area
    pos = cursorPos + Vec2f(map.tilesize * 0.2f, map.tilesize * 0.2f);
    CMap::Sector@[] sectors;
    map.getSectorsAtPosition(pos, sectors);
    for (u8 i = 0; i < sectors.length; i++)
    {
        if (sectors[i] is null)
        {
            continue;
        }

		CBlob@ owner = getBlobByNetworkID(sectors[i].ownerID);

        const bool no_build = sectors[i].name == "no build";
        const bool no_solids = sectors[i].name == "no solids";
        const bool no_blobs = sectors[i].name == "no blobs";
		const bool tree_sector = no_build && owner !is null && (owner.hasTag("tree") || owner.hasTag("scenary"));  // Waffle: Allow building platforms on trees
        if (block.name == "spikes")  // Waffle: Allow spike dropping at the top of the map
        {
            const bool has_adjacent = (// Can't place next to something it'd stick to
                map.isTileSolid(pos + Vec2f(0,             map.tilesize))  ||
                map.isTileSolid(pos + Vec2f(0,             -map.tilesize)) ||
                map.isTileSolid(pos + Vec2f(map.tilesize,  0))             ||
                map.isTileSolid(pos + Vec2f(-map.tilesize, 0))
            );
            if (no_build || (no_solids || no_blobs) && has_adjacent)
            {
                return false;
            }
        }
		else if ((block.name == "wooden_platform" || block.name == "bridge") && tree_sector)  // Waffle: Allow building platforms on trees
		{
			continue;
		}
        else if (no_build && block.name != "ladder" || no_solids || no_blobs)  // Waffle: Prevent solids and blobs
        {
            CBlob@ owner = getBlobByNetworkID(sectors[i].ownerID);
            if (owner is null || !owner.hasTag("building") || !isTreeSeed(blob.getCarriedBlob()))
            {
                return false;
            }
        }
    }

	// Are we trying to place a blob on a door/ladder/platform/bridge (usually due to lag)?
	if (fakeHasTileSolidBlobs(cursorPos) && !repairing)
	{
		return false;
	}

	// Are we trying to repair something we aren't supposed to?
	if (repairing && repairBlob !is null)
	{
		// Are we trying to repair a different blob?
		if (repairBlob.getName() != block.name)
		{
			return false;
		}

		// Are we trying to repair something at full health?
		if (repairBlob.getHealth() == repairBlob.getInitialHealth())
		{
			return false;
		}
	}

	return true;
} 

Vec2f getBottomOfCursor(Vec2f cursorPos)
{
	// check at bottom of cursor
	CMap@ map = getMap();
	f32 w = map.tilesize / 2.0f;
	f32 h = map.tilesize / 2.0f;
	return Vec2f(cursorPos.x + w, cursorPos.y + h);
}

void PositionCarried(CBlob@ this, CBlob@ carryBlob)
{
	// rotate towards mouse if object allows
	if (carryBlob.hasTag("place45"))
	{
		f32 distance = 8.0f;
		if (carryBlob.exists("place45 distance"))
			distance = f32(carryBlob.get_s8("place45 distance"));

		f32 angleOffset = 0.0f;
		if (!carryBlob.hasTag("place45 perp"))
			angleOffset = 90.0f;

		Vec2f aimpos = this.getAimPos();
		Vec2f pos = this.getPosition();
		Vec2f aim_vec = (pos - aimpos);
		aim_vec.Normalize();
		f32 angle_step = 45.0f;
		f32 mouseAngle = (int(aim_vec.getAngleDegrees() + (angle_step * 0.5)) / int(angle_step)) * angle_step ;
		if (!this.isFacingLeft()) mouseAngle += 180;

		carryBlob.setAngleDegrees(-mouseAngle + angleOffset);
		AttachmentPoint@ hands = this.getAttachments().getAttachmentPointByName("PICKUP");

		aim_vec *= distance;

		if (hands !is null)
		{
			hands.offset.x = 0 + (aim_vec.x * 2 * (this.isFacingLeft() ? 1.0f : -1.0f)); // if blob config has offset other than 0,0 there is a desync on client, dont know why
			hands.offset.y = -(aim_vec.y * (distance < 0 ? 1.0f : 1.0f));
		}
	}
	else
	{
		if (!carryBlob.hasTag("place norotate"))  // Waffle: Client side building
		{
			carryBlob.setAngleDegrees(0.0f);
			carryBlob.setAngularVelocity(0.0f);
		}
		AttachmentPoint@ hands = this.getAttachments().getAttachmentPointByName("PICKUP");
		if (hands !is null)
		{
			// set the pickup offset according to the pink pixel
			CSprite@ sprite = this.getSprite();

			int layer = 0;
			Vec2f head_offset = getHeadOffset(this, -1, layer);
			if (layer != 0)
			{
				// set the proper offset
				Vec2f off(sprite.getFrameWidth() / 2, -sprite.getFrameHeight() / 2);
				off += Vec2f(-head_offset.x, head_offset.y);
				off.x *= -1.0f;
				hands.offset = off;
			}
			else
			{
				hands.offset.Set(0, 0);
			}

			if (this.isKeyPressed(key_down))      // hack for crouch
			{
				if (this.getName() == "archer" && sprite.isAnimation("crouch")) //hack for archer prone
				{
					hands.offset.y -= 4;
					hands.offset.x += 2;
				}
				else
				{
					hands.offset.y += 2;
				}
			}
		}
	}
}

void onInit(CBlob@ this)
{
	AddCursor(this);
	SetupBuildDelay(this);

	this.addCommandID("placeBlob");
	this.addCommandID("repairBlob");
	this.addCommandID("rotateBlob");
	this.addCommandID("rotateBlobClient");   // Waffle: Client side building
	this.addCommandID("placeBlobRejected");  // Waffle: --

	this.set_u16("build_angle", 0);

	this.getCurrentScript().runFlags |= Script::tick_not_ininventory;  // Waffle: Client side building
	this.getCurrentScript().runFlags |= Script::tick_not_attached;
	this.getCurrentScript().removeIfTag = "dead";

	// Waffle: Cache default hands offset
	AttachmentPoint@ hands = this.getAttachments().getAttachmentPointByName("PICKUP");
	if (hands is null || this.exists(DEFAULT_HANDS_OFFSET_PROP)) return;
	this.set_Vec2f(DEFAULT_HANDS_OFFSET_PROP, hands.offset);
}

void onTick(CBlob@ this)
{
	// Waffle: Client side building
	BlockCursor @bc;
	this.get("blockCursor", @bc);
	if (bc is null) return;
	BuildBlock@ block = getBlockByIndex(this, this.get_u8("buildblob"));

	if (isClient() && block !is null)
	{
		bc.hasReqs = hasRequirements(this.getInventory(), block.reqs, bc.missing, not block.buildOnGround);
	}

	CControls@ controls = this.getControls();
	if (controls is null) return;

	CBlob@ blob = this.getCarriedBlob();
	if (blob !is null)
	{
		if (blob.hasTag("place ignore facing"))
		{
			blob.getSprite().SetFacingLeft(false);
		}

		// hide block in hands when placing close
		if (!blob.isSnapToGrid())
		{
			PositionCarried(this, blob);
		}
		else
		{
			// Waffle: Cache default hands offset
			AttachmentPoint@ hands = this.getAttachments().getAttachmentPointByName("PICKUP");
			if (hands !is null && this.exists(DEFAULT_HANDS_OFFSET_PROP))
			{
				hands.offset = this.get_Vec2f(DEFAULT_HANDS_OFFSET_PROP);
			}

			if (blob.hasTag("place norotate"))
			{
				blob.setAngleDegrees(0.0f);
			}
			else
			{
				blob.setAngleDegrees(this.get_u16("build_angle"));
			}
		}
	}

	//don't build with menus open
	if (getHUD().hasMenus()) return;
	if (!this.isMyPlayer()) return;
	//////////// ONLY MYPLAYER STUFF BEYOND THIS LINE ////////////

	bc.blobActive = false;

	if (isBuildDelayed(this))
	{
		// Waffle: Client side building
		// don't draw blob while waiting to build
		// if (carryBlob !is null)
		// {
		// 	carryBlob.SetVisible(false);
		// }
		return;
	}

	SetTileAimpos(this, bc);
	// check buildable
	bc.buildable = false;
	bc.supported = false;

	// Waffle: Client side building
	if (block is null) return;

	CMap@ map = this.getMap();
	bool snap = block.snapToGrid;

	// Waffle: Client side building
	// if (carryBlob !is null)
	// {
	// 	carryBlob.SetVisible(!carryBlob.hasTag("temp blob"));
	// }

	if (snap) // activate help line
	{
		bc.blobName = block.name;  // Waffle: Add specific type
		bc.blobActive = true;
		bc.blockActive = false;
	}

	if (bc.cursorClose)
	{
		if (snap) // if snaps to grid make cursor
		{
			Vec2f halftileoffset(map.tilesize * 0.5f, map.tilesize * 0.5f);
			f32 tsqr = halftileoffset.LengthSquared() - 1.0f;
			CMap@ map = this.getMap();
			TileType buildtile = 256;   // something else than a tile
			Vec2f bottomPos = getBottomOfCursor(bc.tileAimPos);
			bool overlapped = false;

			if (block.name == "ladder" || block.name == "wooden_platform" || block.name == "bridge")   // Waffle: Allow building platforms on trees
			{
				overlapped = false;
				CBlob@[] buildBlock;

				if (map.getBlobsInRadius(bottomPos, 0.5f, @buildBlock))
				{
					for (uint nearblob_step = 0; nearblob_step < buildBlock.length && !overlapped; ++nearblob_step)
					{
						CBlob@ blob = buildBlock[nearblob_step];

						string bname = blob.getName();
						if (block.name == "ladder")
						{
							if (blob.hasTag("player") || !isBlocking(blob) || !blob.getShape().isStatic())
							{
								continue;
							}
						}
						else if (blob.hasTag("tree"))  // Waffle: Allow building platforms on trees
						{
							continue;
						}

						overlapped = (blob.getPosition() - bottomPos).LengthSquared() < tsqr && isBlocking(blob) && !(blob.getName() == block.name && blob.getHealth() < blob.getInitialHealth());
					}
				}
			}
			else
			{
				// Waffle: Client side building
				const bool isSeed = block.name == "seed";
				CBlob@[] overlapping;
				map.getBlobsInRadius(bottomPos, 0.5f, @overlapping);
				for (u16 i = 0; i < overlapping.length && !overlapped; i++)
				{
					CBlob@ blob = overlapping[i];
					if (blob is null) continue;
					if (isSeed && !blob.getShape().isStatic()) continue;
					overlapped = (blob.getPosition() - bottomPos).LengthSquared() < tsqr && isBlocking(blob) && !(blob.getName() == block.name && blob.getHealth() < blob.getInitialHealth());
				}
			}

			Vec2f tilePos = bc.tileAimPos / map.tilesize;  // Waffle: Client side building
			bc.buildableAtPos = isBuildableAtPos(this, bottomPos, block, bc.sameTileOnBack) && !overlapped && !isGhostBlocked(tilePos);  // Waffle: Client side building
			bc.rayBlocked = isBuildRayBlocked(this.getPosition(), bc.tileAimPos + halftileoffset, bc.rayBlockedPos);
			bc.buildable = bc.buildableAtPos && !bc.rayBlocked;
			bc.supported = block.support > 0 ? map.hasSupportAtPos(bc.tileAimPos) || hasGhostSupport(tilePos) : true;  // Waffle: Client side building
			//printf("bc.buildableAtPos " + bc.buildableAtPos + " bc.supported " + bc.supported );
		}
	}

	// place blob with action1 key
	if (!getHUD().hasButtons())
	{
		if (this.isKeyPressed(key_action1))
		{
			if (snap && bc.cursorClose && bc.hasReqs && bc.buildable && bc.supported)
			{
				CMap@ map = getMap();

				CBlob@ currentBlobAtPos = null;

				CBlob@[] blobsAtPos;
				map.getBlobsAtPosition(getBottomOfCursor(bc.tileAimPos), blobsAtPos);

				for (int i = 0; i < blobsAtPos.size(); i++)
				{
					CBlob@ blobAtPos = blobsAtPos[i];
					
					if (isRepairable(blobAtPos))
					{
						@currentBlobAtPos = getBlobByNetworkID(blobAtPos.getNetworkID());
					}
				}

				CBitStream params;
				params.write_Vec2f(this.getAimPos()); // we're gonna send the aimpos and double-check range on server for safety
				//params.write_Vec2f(getBottomOfCursor(bc.tileAimPos));

				// Waffle: Client side building
				if (currentBlobAtPos !is null && block.name == currentBlobAtPos.getName() && currentBlobAtPos.getHealth() < currentBlobAtPos.getInitialHealth() && currentBlobAtPos.getName() != "ladder")
				{
					params.write_u16(currentBlobAtPos.getNetworkID());
					this.SendCommand(this.getCommandID("repairBlob"), params);
				}
				else
				{
					Vec2f ghostTilePos = map.getTileSpacePosition(bc.tileAimPos);
					AddGhostBlock(
						0,
						block.name,
						block.icon,
						ghostTilePos,
						Texture::width(block.icon) / 2,
						block.noRotate ? 0 : this.get_u16("build_angle"),
						block.name == "seed" ? this.isFacingLeft() : false,
						block.support,
						getRequiredQuantity(block.reqs, "blob", "mat_wood"),
						getRequiredQuantity(block.reqs, "blob", "mat_stone")
					);
					params.write_Vec2f(ghostTilePos);
					this.SendCommand(this.getCommandID("placeBlob"), params);
				}

				// u32 delay = 2 * getCurrentBuildDelay(this);    // Waffle: Don't decrease blob delay
				SetBuildDelay(this, getCurrentBuildDelay(this));  // Waffle: --
				bc.blobActive = false;
			}
			else if (snap && this.isKeyJustPressed(key_action1))
			{
				this.getSprite().PlaySound("NoAmmo.ogg", 0.5);
			}
		}

		// Waffle: Do not rotate when holding an activatable
		string[]@ names;
		if (!this.get("names to activate", @names)) return;

		AttachmentPoint@ hands = this.getAttachments().getAttachmentPointByName("PICKUP");
		CBlob@ held = hands.getOccupied();
		if (this.isKeyJustPressed(key_action3) && (held is null || names.find(held.getName()) == -1))  // Waffle: Do not rotate when holding an activatable
		{
			s8 rotateDir = controls.ActionKeyPressed(AK_BUILD_MODIFIER) ? -1 : 1;

			u16 new_angle = (360 + this.get_u16("build_angle") + 90 * rotateDir) % 360;
			this.set_u16("build_angle", new_angle);

			CBitStream params;
			params.write_u16(new_angle);
			this.SendCommand(this.getCommandID("rotateBlob"), params);
		}
	}
}

void onInit(CSprite@ this)
{
	// Waffle: Client side building
	// this.getCurrentScript().runFlags |= Script::tick_not_attached;
	// this.getCurrentScript().runFlags |= Script::tick_hasattached;
	// this.getCurrentScript().runFlags |= Script::tick_myplayer;
	this.getCurrentScript().removeIfTag = "dead";
}

// render block placement
void onRender(CSprite@ this)
{
	CBlob@ blob = this.getBlob();

	// if (isBuildDelayed(blob))  // Waffle: Client side building
	// {
	// 	return;
	// }

	if (blob.isAttached()) return;  // Waffle: Client side building

	// Waffle: Client side building
	// draw a map block or other blob that snaps to grid
	BuildBlock@ buildBlock = getBlockByIndex(blob, blob.get_u8("buildblob"));

	BlockCursor @bc;
	blob.get("blockCursor", @bc);
	if (bc is null) return;

	u16 buildAngle = 0;
	if (buildBlock !is null && bc.hasReqs && buildBlock.name != "seed")  // Seeds are actual held blobs, don't draw again
	{
		// Waffle: Allow showing when holding pickup
		if (blob.isKeyPressed(key_action2)) return;
		Vec2f offset = HELD_BUILD_BLOCK_OFFSET;
		offset.x *= blob.isFacingLeft() ? -1 : 1;
		buildAngle = buildBlock.noRotate ? 0 : blob.get_u16("build_angle");
		
		DrawGhostBlock(
			buildBlock.icon,
			smoothPos(blob) + offset,
			Texture::width(buildBlock.icon) / 2,
			buildAngle,
			blob.isFacingLeft(),
			SColor(255, 255, 255, 255),
			true,
			this.getZ() + 1.1f,
			true
		);
	}

	if (!blob.isMyPlayer()) return;
	if (getHUD().hasButtons()) return;  // Waffle: Client side building

	Driver@ driver = getDriver();
	SColor color;
	Vec2f pos;
	if (bc.cursorClose && bc.hasReqs && bc.buildable)
	{
		if (bc.buildable && bc.supported)
		{
			color.set(255, 255, 255, 255);
			pos = getBottomOfCursor(bc.tileAimPos);

			// Waffle: Rotate held block when repairing
			CMap@ map = getMap();
			CBlob@[] blobsAtPos;
			map.getBlobsAtPosition(getBottomOfCursor(bc.tileAimPos), blobsAtPos);

			for (int i = 0; i < blobsAtPos.size(); i++)
			{
				CBlob@ blobAtPos = blobsAtPos[i];
				
				if (isRepairable(blobAtPos))
				{
					buildAngle = blobAtPos.getAngleDegrees();
				}
			}
		}
		else
		{
			color.set(255, 255, 46, 50);
			Vec2f offset(0.0f, -1.0f + 1.0f * ((getGameTime() * 0.8f) % 8));
			pos = getBottomOfCursor(bc.tileAimPos) + offset;
		}
	}
	else
	{
		color.set(255, 255, 46, 50);
		const u32 gametime = getGameTime();
		Vec2f offset(-0.2f + 0.4f * (Maths::Sin(getGameTime() * 0.5f)), 0.0f);
		pos = blob.getAimPos() + getCamera().getInterpolationOffset() + offset;
	}
	if (buildBlock !is null)
	{
		DrawGhostBlock(
			buildBlock.icon,
			pos,
			Texture::width(buildBlock.icon) / 2,
			buildAngle,
			buildBlock.name == "seed" ? blob.isFacingLeft() : false,
			color,
			false,
			1000
		);
	}
}

void onCommand(CBlob@ this, u8 cmd, CBitStream @params)
{
	if (isClient())
	{
		if (cmd == this.getCommandID("rotateBlobClient"))
		{
			u16 angle;
			if (!params.saferead_u16(angle)) return;

			// Waffle: Client side block selection
			if (this.isMyPlayer()) return;

			this.set_u16("build_angle", angle);
		}
		else if (cmd == this.getCommandID("placeBlobRejected"))
		{
			if (!this.isMyPlayer()) return;

			Vec2f ghostTilePos;
			if (!params.saferead_Vec2f(ghostTilePos)) return;

			RejectGhostBlock(ghostTilePos);
		}
		return;
	}
	if (!isServer()) return;

	// Waffle: Client side building
	CPlayer@ callerp = getNet().getActiveCommandPlayer();
	if (callerp is null) return;

	CBlob@ caller = callerp.getBlob();
	if (caller !is this) return;

	if (cmd == this.getCommandID("rotateBlob"))
	{
		u16 angle;
		if (!params.saferead_u16(angle) || angle % 90 != 0 || angle >= 360) return;  // Waffle: Clamp rotations

		this.set_u16("build_angle", angle);

		// Waffle: Client side block selection
		CBitStream clientParams;
		clientParams.write_u16(angle);
		this.SendCommand(this.getCommandID("rotateBlobClient"), clientParams);
		return;
	}
	else if (cmd == this.getCommandID("placeBlob"))
	{
		BuildBlock@ block = getBlockByIndex(this, this.get_u8("buildblob"));
		if (block is null) return;

		Vec2f aimpos;
		if (!params.saferead_Vec2f(aimpos)) return;
		
		// Waffle: Client side building
		Vec2f ghostTilePos;
		if (!params.saferead_Vec2f(ghostTilePos)) return;
		
		if (PlaceBlob(this, block, aimpos))
		{
			CPlayer@ p = this.getPlayer();
            if (p !is null)
            {
                GE_BuildBlob(p.getNetworkID(), block.name); // gameplay event for coins
            }
		}
		else  // Waffle: Client side building
		{
			server_RejectGhostBlock(this, this.getCommandID("placeBlobRejected"), ghostTilePos);
		}

	}
	else if (cmd == this.getCommandID("repairBlob"))
	{
		BuildBlock@ block = getBlockByIndex(this, this.get_u8("buildblob"));
		if (block is null) return;

		Vec2f aimpos;
		if (!params.saferead_Vec2f(aimpos)) return;

		u16 repair_id;
		if (!params.saferead_u16(repair_id)) return;
		CBlob @repairBlob = getBlobByNetworkID(repair_id);
		if (repairBlob is null) return;

		// the getHealth() is here because apparently a blob isn't null for a tick (?) after being destroyed
		bool repairing = (repairBlob !is null && repairBlob.getHealth() > 0);

		if (repairing) // is there a blobtile here?
		{
			if (PlaceBlob(this, block, aimpos, true, repairBlob))
			{
				CPlayer@ p = this.getPlayer();
				if (p !is null)
				{
					GE_BuildBlob(p.getNetworkID(), block.name); // gameplay event for coins
                }
			}
		}
		else // there's nothing here so we can place a new one
		{
			if (PlaceBlob(this, block, aimpos))
			{
				CPlayer@ p = this.getPlayer();
				if (p !is null)
				{
					GE_BuildBlob(p.getNetworkID(), block.name); // gameplay event for coins
				}
			}
		}
	}
}

// Waffle: All classes can place trees
void onAttach(CBlob@ this, CBlob@ attached, AttachmentPoint @attachedPoint)
{
	if (this is null || attached is null) return;
	const string name = attached.getName();
	if (name != "bucket" && name != "drill" && name != "seed" && !attached.hasTag("vehicle")) return;
	ClearCarriedBlock(this);
}

void onDetach(CBlob@ this, CBlob@ detached, AttachmentPoint@ attachedPoint)
{
	// Waffle: Client side building
	if (detached.getName() == "seed")
	{
		if (not detached.hasTag('temp blob placed')) return;

		CBlob@ anotherBlob = this.getInventory().getItem(detached.getName());
		if (anotherBlob !is null)
		{
			this.server_Pickup(anotherBlob);
		}
	}
}
