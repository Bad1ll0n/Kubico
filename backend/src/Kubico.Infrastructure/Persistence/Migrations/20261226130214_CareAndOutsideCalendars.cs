using System;
using System.Collections.Generic;
using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace Kubico.Infrastructure.Persistence.Migrations
{
    /// <inheritdoc />
    public partial class CareAndOutsideCalendars : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<DateTimeOffset>(
                name: "AccessUntil",
                table: "Memberships",
                type: "timestamp with time zone",
                nullable: true);

            migrationBuilder.AddColumn<DateTimeOffset>(
                name: "AccessUntil",
                table: "Invites",
                type: "timestamp with time zone",
                nullable: true);

            migrationBuilder.AddColumn<Guid>(
                name: "StayId",
                table: "Invites",
                type: "uuid",
                nullable: true);

            migrationBuilder.CreateTable(
                name: "CareInfos",
                columns: table => new
                {
                    HouseholdId = table.Column<Guid>(type: "uuid", nullable: false),
                    ProtectedData = table.Column<string>(type: "text", nullable: false),
                    UpdatedAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_CareInfos", x => x.HouseholdId);
                    table.ForeignKey(
                        name: "FK_CareInfos_Households_HouseholdId",
                        column: x => x.HouseholdId,
                        principalTable: "Households",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "CareStays",
                columns: table => new
                {
                    Id = table.Column<Guid>(type: "uuid", nullable: false),
                    Version = table.Column<Guid>(type: "uuid", nullable: false),
                    HouseholdId = table.Column<Guid>(type: "uuid", nullable: false),
                    CaregiverUserId = table.Column<Guid>(type: "uuid", nullable: true),
                    CaregiverName = table.Column<string>(type: "character varying(100)", maxLength: 100, nullable: false),
                    StartsAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: false),
                    EndsAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: false),
                    ChildIds = table.Column<List<Guid>>(type: "uuid[]", nullable: false),
                    ProtectedNotes = table.Column<string>(type: "text", nullable: true),
                    CreatedByUserId = table.Column<Guid>(type: "uuid", nullable: true),
                    CreatedAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: false),
                    UpdatedAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_CareStays", x => x.Id);
                    table.ForeignKey(
                        name: "FK_CareStays_Households_HouseholdId",
                        column: x => x.HouseholdId,
                        principalTable: "Households",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                    table.ForeignKey(
                        name: "FK_CareStays_Users_CaregiverUserId",
                        column: x => x.CaregiverUserId,
                        principalTable: "Users",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.SetNull);
                });

            migrationBuilder.CreateTable(
                name: "OutsideCalendars",
                columns: table => new
                {
                    Id = table.Column<Guid>(type: "uuid", nullable: false),
                    Version = table.Column<Guid>(type: "uuid", nullable: false),
                    HouseholdId = table.Column<Guid>(type: "uuid", nullable: false),
                    Name = table.Column<string>(type: "character varying(60)", maxLength: 60, nullable: false),
                    ProtectedUrl = table.Column<string>(type: "text", nullable: false),
                    MemberUserId = table.Column<Guid>(type: "uuid", nullable: true),
                    Visibility = table.Column<string>(type: "character varying(20)", maxLength: 20, nullable: false),
                    OwnerUserId = table.Column<Guid>(type: "uuid", nullable: true),
                    CreatedByUserId = table.Column<Guid>(type: "uuid", nullable: false),
                    CreatedAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: false),
                    NextCheckAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: false),
                    ReadAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: true),
                    FailingSince = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: true),
                    ETag = table.Column<string>(type: "text", nullable: true),
                    ContentHash = table.Column<string>(type: "text", nullable: true),
                    ExpandedAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: true),
                    Unsupported = table.Column<int>(type: "integer", nullable: false)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_OutsideCalendars", x => x.Id);
                    table.CheckConstraint("CK_OutsideCalendars_Owner", "(\"Visibility\" = 'Household') = (\"OwnerUserId\" IS NULL)");
                    table.ForeignKey(
                        name: "FK_OutsideCalendars_Households_HouseholdId",
                        column: x => x.HouseholdId,
                        principalTable: "Households",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                    table.ForeignKey(
                        name: "FK_OutsideCalendars_Users_MemberUserId",
                        column: x => x.MemberUserId,
                        principalTable: "Users",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                    table.ForeignKey(
                        name: "FK_OutsideCalendars_Users_OwnerUserId",
                        column: x => x.OwnerUserId,
                        principalTable: "Users",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateTable(
                name: "OutsideEvents",
                columns: table => new
                {
                    Id = table.Column<Guid>(type: "uuid", nullable: false),
                    CalendarId = table.Column<Guid>(type: "uuid", nullable: false),
                    Title = table.Column<string>(type: "character varying(200)", maxLength: 200, nullable: true),
                    Location = table.Column<string>(type: "character varying(200)", maxLength: 200, nullable: true),
                    StartsAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: true),
                    EndsAt = table.Column<DateTimeOffset>(type: "timestamp with time zone", nullable: true),
                    StartDate = table.Column<DateOnly>(type: "date", nullable: true),
                    EndDate = table.Column<DateOnly>(type: "date", nullable: true)
                },
                constraints: table =>
                {
                    table.PrimaryKey("PK_OutsideEvents", x => x.Id);
                    table.ForeignKey(
                        name: "FK_OutsideEvents_OutsideCalendars_CalendarId",
                        column: x => x.CalendarId,
                        principalTable: "OutsideCalendars",
                        principalColumn: "Id",
                        onDelete: ReferentialAction.Cascade);
                });

            migrationBuilder.CreateIndex(
                name: "IX_Memberships_AccessUntil",
                table: "Memberships",
                column: "AccessUntil");

            migrationBuilder.CreateIndex(
                name: "IX_Invites_StayId",
                table: "Invites",
                column: "StayId");

            migrationBuilder.CreateIndex(
                name: "IX_CareStays_CaregiverUserId",
                table: "CareStays",
                column: "CaregiverUserId");

            migrationBuilder.CreateIndex(
                name: "IX_CareStays_HouseholdId_EndsAt",
                table: "CareStays",
                columns: new[] { "HouseholdId", "EndsAt" });

            migrationBuilder.CreateIndex(
                name: "IX_OutsideCalendars_HouseholdId",
                table: "OutsideCalendars",
                column: "HouseholdId");

            migrationBuilder.CreateIndex(
                name: "IX_OutsideCalendars_MemberUserId",
                table: "OutsideCalendars",
                column: "MemberUserId");

            migrationBuilder.CreateIndex(
                name: "IX_OutsideCalendars_NextCheckAt",
                table: "OutsideCalendars",
                column: "NextCheckAt");

            migrationBuilder.CreateIndex(
                name: "IX_OutsideCalendars_OwnerUserId",
                table: "OutsideCalendars",
                column: "OwnerUserId");

            migrationBuilder.CreateIndex(
                name: "IX_OutsideEvents_CalendarId_StartDate",
                table: "OutsideEvents",
                columns: new[] { "CalendarId", "StartDate" });

            migrationBuilder.CreateIndex(
                name: "IX_OutsideEvents_CalendarId_StartsAt",
                table: "OutsideEvents",
                columns: new[] { "CalendarId", "StartsAt" });

            migrationBuilder.AddForeignKey(
                name: "FK_Invites_CareStays_StayId",
                table: "Invites",
                column: "StayId",
                principalTable: "CareStays",
                principalColumn: "Id",
                onDelete: ReferentialAction.Cascade);
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropForeignKey(
                name: "FK_Invites_CareStays_StayId",
                table: "Invites");

            migrationBuilder.DropTable(
                name: "CareInfos");

            migrationBuilder.DropTable(
                name: "CareStays");

            migrationBuilder.DropTable(
                name: "OutsideEvents");

            migrationBuilder.DropTable(
                name: "OutsideCalendars");

            migrationBuilder.DropIndex(
                name: "IX_Memberships_AccessUntil",
                table: "Memberships");

            migrationBuilder.DropIndex(
                name: "IX_Invites_StayId",
                table: "Invites");

            migrationBuilder.DropColumn(
                name: "AccessUntil",
                table: "Memberships");

            migrationBuilder.DropColumn(
                name: "AccessUntil",
                table: "Invites");

            migrationBuilder.DropColumn(
                name: "StayId",
                table: "Invites");
        }
    }
}
