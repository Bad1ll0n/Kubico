using System;
using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace Kubico.Infrastructure.Persistence.Migrations
{
    /// <inheritdoc />
    public partial class PrivateEvents : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<string>(
                name: "PushBody",
                table: "Notifications",
                type: "character varying(500)",
                maxLength: 500,
                nullable: true);

            migrationBuilder.AddColumn<string>(
                name: "PushTitle",
                table: "Notifications",
                type: "character varying(200)",
                maxLength: 200,
                nullable: true);

            migrationBuilder.AddColumn<bool>(
                name: "CalendarFeedIncludesPrivate",
                table: "Memberships",
                type: "boolean",
                nullable: false,
                defaultValue: false);

            migrationBuilder.AddColumn<Guid>(
                name: "OwnerUserId",
                table: "CalendarEvents",
                type: "uuid",
                nullable: true);

            migrationBuilder.AddColumn<string>(
                name: "Visibility",
                table: "CalendarEvents",
                type: "character varying(20)",
                maxLength: 20,
                nullable: false,
                defaultValue: "Household");

            migrationBuilder.AddColumn<string>(
                name: "ImportVisibility",
                table: "CalendarConnections",
                type: "character varying(20)",
                maxLength: 20,
                nullable: false,
                defaultValue: "Household");

            migrationBuilder.AddColumn<bool>(
                name: "IsOwnerOnly",
                table: "ActivityEntries",
                type: "boolean",
                nullable: false,
                defaultValue: false);

            migrationBuilder.CreateIndex(
                name: "IX_CalendarEvents_OwnerUserId",
                table: "CalendarEvents",
                column: "OwnerUserId");

            migrationBuilder.AddCheckConstraint(
                name: "CK_CalendarEvents_Owner",
                table: "CalendarEvents",
                sql: "(\"Visibility\" = 'Household') = (\"OwnerUserId\" IS NULL)");

            migrationBuilder.AddForeignKey(
                name: "FK_CalendarEvents_Users_OwnerUserId",
                table: "CalendarEvents",
                column: "OwnerUserId",
                principalTable: "Users",
                principalColumn: "Id",
                onDelete: ReferentialAction.Cascade);
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropForeignKey(
                name: "FK_CalendarEvents_Users_OwnerUserId",
                table: "CalendarEvents");

            migrationBuilder.DropIndex(
                name: "IX_CalendarEvents_OwnerUserId",
                table: "CalendarEvents");

            migrationBuilder.DropCheckConstraint(
                name: "CK_CalendarEvents_Owner",
                table: "CalendarEvents");

            migrationBuilder.DropColumn(
                name: "PushBody",
                table: "Notifications");

            migrationBuilder.DropColumn(
                name: "PushTitle",
                table: "Notifications");

            migrationBuilder.DropColumn(
                name: "CalendarFeedIncludesPrivate",
                table: "Memberships");

            migrationBuilder.DropColumn(
                name: "OwnerUserId",
                table: "CalendarEvents");

            migrationBuilder.DropColumn(
                name: "Visibility",
                table: "CalendarEvents");

            migrationBuilder.DropColumn(
                name: "ImportVisibility",
                table: "CalendarConnections");

            migrationBuilder.DropColumn(
                name: "IsOwnerOnly",
                table: "ActivityEntries");
        }
    }
}
