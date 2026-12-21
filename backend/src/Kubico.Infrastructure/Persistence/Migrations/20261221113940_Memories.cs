using System;
using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace Kubico.Infrastructure.Persistence.Migrations
{
    /// <inheritdoc />
    public partial class Memories : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<bool>(
                name: "IsMemory",
                table: "WallPosts",
                type: "boolean",
                nullable: false,
                defaultValue: false);

            migrationBuilder.AddColumn<DateOnly>(
                name: "MemoryDate",
                table: "WallPosts",
                type: "date",
                nullable: true);

            // As fotografias que já estão no mural entram no álbum, no dia em que se puseram (em UTC: chega).
            migrationBuilder.Sql(
                """UPDATE "WallPosts" SET "MemoryDate" = ("CreatedAt" AT TIME ZONE 'UTC')::date WHERE "HasPhoto";""");

            migrationBuilder.CreateIndex(
                name: "IX_WallPosts_HouseholdId_MemoryDate",
                table: "WallPosts",
                columns: new[] { "HouseholdId", "MemoryDate" });
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropIndex(
                name: "IX_WallPosts_HouseholdId_MemoryDate",
                table: "WallPosts");

            migrationBuilder.DropColumn(
                name: "IsMemory",
                table: "WallPosts");

            migrationBuilder.DropColumn(
                name: "MemoryDate",
                table: "WallPosts");
        }
    }
}
